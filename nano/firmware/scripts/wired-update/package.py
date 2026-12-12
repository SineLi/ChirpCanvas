"""Build and upload a development release over an explicitly selected USB ADB device."""
import argparse
import hashlib
from pathlib import Path
import re
import shutil
import subprocess
import sys


BOARD = "chirpcanvas-rv1103-main"
UPDATE_ROOT = "/var/lib/chirpcanvas-wired-update"
PANEL_FILES = (
    "backgrounds.bin", "bird_index.bin", "bird_light.bin", "birds.bin", "full_clear.bin",
    "glyphs.bin", "hold_phase1.bin", "hold_phase2.bin", "hold_phase3.bin", "ink.bin",
    "qr.bin", "qual_phase1.bin", "qual_phase2.bin", "qual_phase3.bin", "zero.bin",
)


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def pack(args):
    if not 1 <= args.sequence <= 99_999_999 or not re.fullmatch(r"[A-Za-z0-9.-]{1,7}", args.version):
        raise ValueError("Invalid sequence or release version")
    if not all(1 <= n <= 65535 for n in (args.model_version, args.catalog_version, args.rules_version)):
        raise ValueError("Model, catalog and rules versions must fit uint16")
    if not re.fullmatch(r"[0-9a-f]{64}", args.effective_sha):
        raise ValueError("Invalid effective model hash")
    if args.model_mode != "full" and args.overlay is None:
        raise ValueError("An overlay file is required for either overlay mode")
    if args.model_mode == "full" and (args.overlay or digest(args.model) != args.effective_sha):
        raise ValueError("A full model must match the effective hash and use no overlay")
    payloads = [
        ("service", args.service, True), ("labels.json", args.labels, True),
        ("model.rknn", args.model, args.model_mode == "full"),
    ]
    if args.model_mode != "full":
        payloads.append(("overlay.pages", args.overlay, args.model_mode == "overlay"))
    payloads.extend((f"panel/{name}", args.panel / name, args.panel_mode == "package") for name in PANEL_FILES)
    lines = [
        "CHIRPCANVAS-UPDATE-1", args.board, str(args.sequence), args.version, args.model_mode, args.panel_mode,
        f"{args.model_version} {args.catalog_version} {args.rules_version} {args.effective_sha}",
    ]
    lines.extend(f"{digest(path)} {name}" for name, path, _ in payloads)
    args.out.mkdir()
    for name, path, include in payloads:
        if include:
            target = args.out / name
            target.parent.mkdir(exist_ok=True)
            shutil.copyfile(path, target)
    manifest = args.out / "manifest"
    manifest.write_bytes(("\n".join(lines) + "\n").encode("ascii"))
    subprocess.run([
        args.openssl, "pkeyutl", "-sign", "-rawin", "-inkey", str(args.key), "-in", str(manifest),
        "-out", str(args.out / "signature"),
    ], check=True)
    print(f"manifest_sha256={digest(manifest)}")


def upload(args):
    if not re.fullmatch(r"[-A-Za-z0-9_]+", args.serial):
        raise ValueError("Specify a USB ADB serial")
    adb = [args.adb, "-s", args.serial]
    usb_serial = subprocess.check_output([args.adb, "-d", "get-serialno"], text=True, timeout=15).strip()
    if usb_serial != args.serial:
        raise RuntimeError("Expected serial is not the selected USB ADB device")

    def shell(command, timeout=60):
        # Some first-board adbd builds return the local exit code for a PTY.
        # The explicit marker also works on builds that always report zero.
        remote = f"{command}; rc=$?; printf '\\nCHIRP_EXIT=%s\\n' \"$rc\"; exit \"$rc\""
        result = subprocess.run([*adb, "shell", remote], text=True, capture_output=True, timeout=timeout)
        output, _, marker = result.stdout.rpartition("CHIRP_EXIT=")
        print(output, end="")
        if result.returncode or marker.strip() != "0":
            raise RuntimeError(result.stderr or f"Updater command failed: {command}")
        return output

    files = sorted(path for path in args.package.rglob("*") if path.is_file())
    if not {"manifest", "signature", "service", "labels.json"}.issubset({p.name for p in files}):
        raise ValueError("Incomplete package")
    for path in files:
        relative = path.relative_to(args.package).as_posix()
        if path.is_symlink() or not re.fullmatch(r"(?:panel/)?[a-z][a-z0-9_.-]*", relative):
            raise ValueError(f"Invalid package member: {relative}")
    kib = 32 + sum((path.stat().st_size + 1023) // 1024 for path in files)
    updater = f"{UPDATE_ROOT}/update.sh"
    response = shell(f"{updater} prepare {kib}")
    try:
        destinations = re.findall(r"^UPLOAD_DIR=(\S+)", response, re.MULTILINE)
        inbox = destinations[0] if destinations else f"{UPDATE_ROOT}/inbox"
        if len(destinations) > 1 or inbox not in (f"{UPDATE_ROOT}/inbox", f"{UPDATE_ROOT}/payload/inbox"):
            raise RuntimeError("Unexpected on-device upload directory")
        if "UPLOAD_BEGIN=required" not in response.splitlines():
            raise RuntimeError("Update the board-side updater before uploading")

        def push(path):
            name = path.relative_to(args.package).as_posix()
            subprocess.run([*adb, "push", str(path), f"{inbox}/{name}"], check=True, timeout=180)

        metadata = (args.package / "manifest", args.package / "signature")
        for path in metadata:
            push(path)
        shell(f"{updater} begin", timeout=90)
        if (args.package / "panel").is_dir():
            shell(f"mkdir {inbox}/panel")
        for path in files:
            if path not in metadata:
                push(path)
        shell(f"{updater} apply", timeout=180)
    except (Exception, KeyboardInterrupt):
        try:
            shell(f"{updater} cancel", timeout=120)
        except (RuntimeError, subprocess.SubprocessError, OSError) as error:
            print(f"Could not confirm cancellation: {error}", file=sys.stderr)
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(required=True)
    build = commands.add_parser("pack")
    for name in ("out", "key", "service", "labels", "model", "panel"):
        build.add_argument(f"--{name}", required=True, type=Path)
    build.add_argument("--overlay", type=Path)
    build.add_argument("--model-mode", required=True, choices=("full", "overlay", "base-overlay"))
    build.add_argument("--panel-mode", required=True, choices=("base", "package"))
    for name in ("sequence", "model-version", "catalog-version", "rules-version"):
        build.add_argument(f"--{name}", required=True, type=int)
    build.add_argument("--version", required=True)
    build.add_argument("--effective-sha", required=True)
    build.add_argument("--board", default=BOARD)
    build.add_argument("--openssl", default="openssl")
    build.set_defaults(run=pack)
    send = commands.add_parser("upload")
    send.add_argument("--serial", required=True)
    send.add_argument("--package", required=True, type=Path)
    send.add_argument("--adb", default="adb")
    send.set_defaults(run=upload)
    args = parser.parse_args()
    args.run(args)


if __name__ == "__main__":
    main()
