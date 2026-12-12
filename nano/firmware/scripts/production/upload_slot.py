"""Send a signed slot image through USB ADB without persistent staging."""
import argparse
import hashlib
from pathlib import Path
import re
import shutil
import socket
import subprocess
import tempfile
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", required=True)
    parser.add_argument("image", type=Path)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("signature", type=Path)
    args = parser.parse_args()
    if not re.fullmatch(r"[A-Za-z0-9_-]+", args.serial):
        raise ValueError("Use a USB ADB serial")
    if subprocess.check_output(["adb", "-d", "get-serialno"], text=True).strip() != args.serial:
        raise RuntimeError("Unexpected USB device")
    adb = ["adb", "-s", args.serial]
    manifest = args.manifest.read_text(encoding="ascii").splitlines()
    if len(manifest) != 6 or args.image.stat().st_size != int(manifest[4]):
        raise ValueError("Image length does not match its manifest")
    with args.image.open("rb") as image:
        if hashlib.file_digest(image, "sha256").hexdigest() != manifest[5]:
            raise ValueError("Image hash does not match its manifest")

    def control(command):
        remote = f'/usr/bin/chirp-slot {command}; r=$?; printf "\\nSLOT_EXIT=%s\\n" "$r"; exit "$r"'
        result = subprocess.run([*adb, "shell", remote], capture_output=True, text=True, timeout=140)
        output, _, status = result.stdout.rpartition("SLOT_EXIT=")
        print(output, end="", flush=True)
        if result.returncode or status.strip() != "0":
            raise RuntimeError(result.stderr or f"Slot command failed: {command}")

    subprocess.run([*adb, "push", str(args.manifest), "/run/chirp-slot.manifest"], check=True)
    subprocess.run([*adb, "push", str(args.signature), "/run/chirp-slot.signature"], check=True)
    port = int(subprocess.check_output([*adb, "forward", "tcp:0", "tcp:48711"], text=True).strip())
    prepared = False
    try:
        control("prepare")
        prepared = True
        with tempfile.TemporaryFile() as output:
            writer = subprocess.Popen(
                [*adb, "shell", '/usr/bin/chirp-slot write; r=$?; printf "\\nSTREAM_EXIT=%s\\n" "$r"; exit "$r"'],
                stdout=output, stderr=subprocess.STDOUT,
            )
            try:
                deadline = time.monotonic() + 20
                while True:
                    try:
                        channel = socket.create_connection(("127.0.0.1", port), timeout=2)
                    except OSError:
                        if writer.poll() is not None or time.monotonic() >= deadline:
                            raise
                        time.sleep(0.2)
                        continue
                    # The forwarding endpoint can accept a local socket before the
                    # remote loopback listener is ready, then close it immediately.
                    channel.settimeout(10)
                    try:
                        ready = channel.recv(1)
                    except TimeoutError:
                        ready = None
                    if ready == b"U":
                        break
                    channel.close()
                    if writer.poll() is not None or time.monotonic() >= deadline:
                        raise RuntimeError("The device did not acknowledge the stream")
                    time.sleep(0.2)
                with channel, args.image.open("rb") as image, channel.makefile("wb") as stream:
                    channel.settimeout(45)
                    shutil.copyfileobj(image, stream, length=65536)
                    stream.flush()
                    channel.shutdown(socket.SHUT_WR)
                writer.wait(timeout=120)
                output.seek(0)
                transcript = output.read().decode(errors="replace")
                print(transcript, end="")
                if writer.returncode or "STREAM_EXIT=0" not in transcript.splitlines():
                    raise RuntimeError("Device did not finish the image write")
            finally:
                if writer.poll() is None:
                    writer.kill()
                    writer.wait()
        control("finish")
    except (Exception, KeyboardInterrupt):
        if prepared:
            try:
                control("cancel")
            except (RuntimeError, OSError, subprocess.SubprocessError) as error:
                print(f"Cancellation could not be confirmed: {error}")
        raise
    finally:
        subprocess.run([*adb, "forward", "--remove", f"tcp:{port}"], check=True)


if __name__ == "__main__":
    main()
