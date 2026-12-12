"""Run on Linux with no USB device, mounts or UBI volumes."""
from contextlib import redirect_stdout
import hashlib
import io
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import upload_slot


class UploadTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.state = self.root / "selection"
        self.state.write_text("stable a b - 3 -\n")
        self.running = self.root / "running"
        self.running.touch()
        source = Path(__file__).with_name("slotctl").read_text()
        functions, dispatch = source.split("\nsame_board\n")
        self.script = self.root / "slotctl"
        self.script.write_text(
            functions.replace("run=/run/chirpcanvas", "run=$PWD")
            .replace("state=/data/update/selection", "state=$run/selection")
            .replace("/sys/class/ubi/$dev/", "$run/")
            + """
sync() { :; }
mtd_id() { echo 1; }
mount_data() { :; }
mount_has() { return 1; }
read_envelope() { requested=4; }
slot_dev() { test "$1" = b && echo fake; }
running() { test -f running; }
stop_service() { rm -f running; test ! -f fail_stop; }
start_release() { test "$1" = a && touch running; }
event() { test ! -f fail_event; }
"""
            + dispatch
        )
        (self.root / "type").write_text("static")
        (self.root / "reserved_ebs").write_text("352")

    def slot(self, *args):
        return subprocess.call(["sh", self.script, *args], cwd=self.root)

    def assert_resumed(self):
        self.assertEqual(self.state.read_text(), "stable a b - 3 -\n")
        self.assertTrue(self.running.exists())

    def test_prepare_failure_and_retry(self):
        for failure in ["fail_stop", "fail_event"]:
            marker = self.root / failure
            marker.touch()
            self.assertNotEqual(self.slot("prepare"), 0)
            self.assert_resumed()
            marker.unlink()
        self.assertEqual(self.slot("prepare"), 0)
        self.assertEqual(self.slot("cancel"), 0)
        self.assert_resumed()

    def test_cancel_requires_own_receiving_session(self):
        owner, other = "a" * 32, "b" * 32
        self.assertEqual(self.slot("prepare", owner), 0)
        self.assertNotEqual(self.slot("prepare", other), 0)
        self.assertNotEqual(self.slot("cancel", other), 0)
        self.assertNotEqual(self.slot("cancel"), 0)
        self.assertFalse(self.running.exists())
        self.state.write_text(self.state.read_text().replace("receiving", "pending"))
        self.assertNotEqual(self.slot("cancel", owner), 0)
        self.assertTrue(self.state.read_text().startswith("pending "))

    def test_missing_prepare_receipt(self):
        image = self.root / "image"
        image.write_bytes(b"x")
        manifest = self.root / "manifest"
        manifest.write_text("\n" * 4 + "1\n" + hashlib.sha256(b"x").hexdigest())
        commands = []
        run = subprocess.run

        def adb(args, **kwargs):
            if args[3:5] == ["shell", "rm"] or args[3] != "shell":
                return subprocess.CompletedProcess(args, 0)
            command = args[4].split(";")[0].split()[1:]
            commands.append(command)
            result = run(["sh", self.script, *command], cwd=self.root, **kwargs)
            self.assertEqual(result.returncode, 0)
            if command[0] != "prepare":
                result.stdout += "\nSLOT_EXIT=0\n"
            return result

        argv = ["upload", "--serial", "fake", str(image), str(manifest), "sig"]
        with patch("sys.argv", argv), patch.object(subprocess, "run", adb), \
                patch.object(subprocess, "check_output", side_effect=["fake", "1234"]), \
                redirect_stdout(io.StringIO()), self.assertRaisesRegex(RuntimeError, "prepare"):
            upload_slot.main()
        self.assertEqual(commands[-1], ["cancel", commands[1][1]])
        self.assert_resumed()


if __name__ == "__main__":
    unittest.main()
