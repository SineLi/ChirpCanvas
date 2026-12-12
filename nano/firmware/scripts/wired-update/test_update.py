"""Linux transaction regression test with real signatures and a fake board adapter."""
from pathlib import Path
import hashlib
import shutil
import subprocess
import sys
import tempfile
import unittest

from package import BOARD, PANEL_FILES


HERE = Path(__file__).resolve().parent


class UpdateTransactionTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.boot_number = 0
        self.key = self.root / "key.pem"
        subprocess.run(["openssl", "genpkey", "-algorithm", "ed25519", "-out", self.key], check=True)
        subprocess.run(["openssl", "pkey", "-in", self.key, "-pubout", "-out", self.root / "public.pem"], check=True)
        subprocess.run([
            "cc", "-DCHIRP_LIBCRYPTO=\"libcrypto.so.3\"", "-o", self.root / "verify-signature",
            HERE / "verify-signature.c", "-ldl",
        ], check=True)
        self.update = self.root / "update.sh"
        shutil.copyfile(HERE / "update.sh", self.update)
        self.update.chmod(0o700)
        (self.root / "platform.sh").write_text("""board_type=chirpcanvas-rv1103-main
boot_id=$root/boot-id
legacy_boot=$root/legacy.sh
legacy_service=legacy
legacy_version=$root/legacy-version
base_model=$root/model
base_overlay=$root/overlay
base_panel=$root/base-panel
health=$root/health
board_matches() { return 0; }
prepare_platform() { return 0; }
prepare_update_store() { test -d "$root/payload"; }
release_info() { head -n1 "$1"; }
release_alive() { test "$(cat "$root/alive" 2>/dev/null)" = "$1"; }
legacy_ready() { return 0; }
capture_closed() { test ! -e "$root/alive"; }
stop_release() { if release_alive "$1"; then rm "$root/alive"; fi; }
start_release() {
    test ! -e "$root/alive" || return 1
    if grep -q FAIL "$1"; then return 1; fi
    if grep -Fxq "$1" "$root/exit-after-fork"; then return 0; fi
    printf '%s\\n' "$1" > "$root/alive"
    if grep -Fxq "$1" "$root/no-health"; then return 0; fi
    echo 'npu=ok live_pcm_periods=100' > "$health"
}
sleep() { :; }
""")
        legacy = self.root / "legacy.sh"
        legacy.write_text("""#!/bin/sh
root=$(dirname "$0")
if test "$1" = start && test ! -e "$root/fail-legacy"; then
    echo legacy > "$root/alive"
fi
""")
        legacy.chmod(0o700)
        for name in ("alive", "boot-id", "legacy-version", "model", "overlay", "saved-settings",
                     "exit-after-fork", "no-health"):
            (self.root / name).write_text("legacy\n")
        panel = self.root / "base-panel"
        panel.mkdir()
        for name in PANEL_FILES:
            (panel / name).write_text(name)

    def run_update(self, *args, success=True):
        result = subprocess.run([self.update, *args], capture_output=True, text=True, timeout=20)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        return result.stdout

    def upload(self, sequence, *, board=BOARD, corrupt=None, fail=False,
               model_mode="base-overlay", panel_mode="base", begin_success=True, metadata_only=False):
        model_hash = hashlib.sha256((self.root / "model").read_bytes()).hexdigest()
        version = f"u{sequence}"
        service = self.root / "source"
        service.write_text(f"{version} 2 2 37907 {model_hash}\n" + ("FAIL\n" if fail else ""))
        prepare = self.run_update("prepare", "20")
        inbox = Path(prepare.splitlines()[0].removeprefix("UPLOAD_DIR="))
        self.assertIn(inbox, (self.root / "inbox", self.root / "payload/inbox"))
        local = self.root / "local-package"
        overlay = [] if model_mode == "full" else ["--overlay", str(self.root / "overlay")]
        subprocess.run([
            sys.executable, HERE / "package.py", "pack", "--out", local, "--key", self.key,
            "--service", service, "--labels", service, "--model", self.root / "model",
            "--panel", self.root / "base-panel", *overlay,
            "--model-mode", model_mode, "--panel-mode", panel_mode, "--sequence", str(sequence),
            "--model-version", "2", "--catalog-version", "2", "--rules-version", "37907",
            "--effective-sha", model_hash, "--version", version, "--board", board,
        ], check=True, stdout=subprocess.DEVNULL)
        if corrupt:
            with (local / corrupt).open("ab") as member:
                member.write(b"bad")
        for name in ("manifest", "signature"):
            (local / name).rename(inbox / name)
        output = self.run_update("begin", success=begin_success)
        if begin_success:
            self.assertIn("PAUSED", output)
            self.assertFalse((self.root / "alive").exists())
            if not metadata_only:
                for member in local.iterdir():
                    member.rename(inbox / member.name)
        else:
            self.run_update("cancel")
        shutil.rmtree(local)
        return output

    def next_boot(self):
        self.boot_number += 1
        (self.root / "alive").unlink(missing_ok=True)
        (self.root / "health").unlink(missing_ok=True)
        (self.root / "boot-id").write_text(f"boot-{self.boot_number}\n")

    def test_rejection_commit_rollback_and_interrupted_boot(self):
        for changes, reason in (
            ({"corrupt": "signature"}, "manifest signature"),
            ({"board": "other"}, "board type"),
        ):
            self.assertIn(reason, self.upload(1, **changes, begin_success=False))
            self.assertEqual((self.root / "alive").read_text(), "legacy\n")
        self.upload(1, corrupt="service")
        self.assertIn("payload sha256 service", self.run_update("apply", success=False))
        self.assertEqual((self.root / "alive").read_text(), "legacy\n")
        self.upload(1)
        self.assertIn("PENDING", self.run_update("apply"))
        self.assertIn("waiting for reboot", self.run_update("start"))
        self.next_boot()
        self.assertIn("COMMIT version=u1", self.run_update("start"))
        self.assertIn("current=1 previous=legacy", self.run_update("status"))
        self.assertIn("stale", self.upload(1, corrupt="service", begin_success=False))

        self.upload(2, fail=True)
        self.run_update("apply")
        self.next_boot()
        self.assertIn("ROLLBACK failed=2 running=1", self.run_update("start"))
        self.assertIn("current=1 previous=legacy candidate=- floor=1", self.run_update("status"))
        self.run_update("discard", "2")

        self.upload(3)
        self.run_update("apply")
        self.next_boot()
        (self.root / "selection").write_text("trying 1 legacy 3 1\n")
        self.assertIn("ROLLBACK failed=3 running=1", self.run_update("start"))
        self.assertEqual((self.root / "saved-settings").read_text(), "legacy\n")
        self.run_update("discard", "1", success=False)

    def test_packaged_model_and_panel(self):
        self.upload(1, model_mode="full", panel_mode="package", corrupt="panel/glyphs.bin")
        self.assertIn("payload sha256 panel/glyphs.bin", self.run_update("apply", success=False))
        self.upload(1, model_mode="full", panel_mode="package")
        self.run_update("apply")
        self.next_boot()
        self.assertIn("COMMIT version=u1", self.run_update("start"))
        self.upload(2, model_mode="overlay", panel_mode="package")
        self.run_update("apply")
        self.next_boot()
        self.assertIn("COMMIT version=u2", self.run_update("start"))
        self.assertIn("current=2 previous=1", self.run_update("status"))

    def test_committed_boot_falls_back_when_launching_child_exits(self):
        self.assert_committed_boot_falls_back("exit-after-fork", "process_exited")

    def test_cancel_and_reboot_with_incomplete_payload(self):
        self.upload(1, metadata_only=True)
        self.assertIn("RESUME reason=cancelled", self.run_update("cancel"))
        self.assertEqual((self.root / "alive").read_text(), "legacy\n")
        self.upload(1, metadata_only=True)
        self.next_boot()
        self.assertIn("RESUME reason=interrupted", self.run_update("start"))
        self.assertEqual((self.root / "alive").read_text(), "legacy\n")
        self.assertFalse((self.root / "inbox").exists())

    def test_reject_apply_without_stopping_the_resident(self):
        self.run_update("prepare", "20")
        self.assertIn("call begin", self.run_update("apply", success=False))
        self.assertEqual((self.root / "alive").read_text(), "legacy\n")

    def test_dedicated_store_and_fallback_to_root_release(self):
        self.upload(1)
        self.run_update("apply")
        self.next_boot()
        self.assertIn("COMMIT version=u1", self.run_update("start"))

        (self.root / "use-dedicated-store").touch()
        self.assertIn("STORAGE dedicated volume unavailable", self.run_update("prepare", "20", success=False))
        mountpoint = self.root / "payload"
        mountpoint.mkdir()
        self.upload(2, model_mode="full", panel_mode="package")
        self.assertTrue((mountpoint / "inbox/model.rknn").is_file())
        self.run_update("apply")
        self.assertTrue((mountpoint / "releases/2/model.rknn").is_file())
        self.assertTrue((self.root / "releases/1/service").is_file())
        self.next_boot()
        self.assertIn("COMMIT version=u2", self.run_update("start"))

        mountpoint.rename(self.root / "detached")
        self.next_boot()
        result = self.run_update("start")
        self.assertIn("FALLBACK failed=2 previous=1", result)
        self.assertIn("HEALTH sequence=1", result)
        self.assertIn("current=1 previous=legacy candidate=- floor=2", self.run_update("status"))

    def test_committed_boot_stops_unready_child_before_fallback(self):
        self.assert_committed_boot_falls_back("no-health", "health_timeout")

    def test_returns_failure_when_legacy_fallback_exits(self):
        self.upload(1)
        self.run_update("apply")
        self.next_boot()
        self.assertIn("COMMIT version=u1", self.run_update("start"))
        self.next_boot()
        (self.root / "exit-after-fork").write_text(f"{self.root / 'releases/1/service'}\n")
        (self.root / "fail-legacy").touch()
        output = self.run_update("start", success=False)
        self.assertIn("FALLBACK failed=1 previous=legacy", output)
        self.assertIn("START_FAILED sequence=legacy reason=process_exited", output)

    def assert_committed_boot_falls_back(self, fault, reason):
        for number in (1, 2):
            self.upload(number)
            self.run_update("apply")
            self.next_boot()
            self.assertIn(f"COMMIT version=u{number}", self.run_update("start"))
        current = self.root / "releases/2/service"
        previous = self.root / "releases/1/service"
        self.next_boot()
        (self.root / fault).write_text(f"{current}\n")

        output = self.run_update("start")
        self.assertIn(f"START_FAILED sequence=2 reason={reason}", output)
        self.assertIn("FALLBACK failed=2 previous=1", output)
        self.assertIn("HEALTH sequence=1", output)
        self.assertEqual((self.root / "alive").read_text(), f"{previous}\n")
        self.assertIn("current=1 previous=legacy candidate=- floor=2", self.run_update("status"))


if __name__ == "__main__":
    unittest.main()
