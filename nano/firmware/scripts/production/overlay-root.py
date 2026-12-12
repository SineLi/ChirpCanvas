"""Prepare a production overlay on a host-extracted first-board root tree."""
from pathlib import Path
import hashlib
import shutil
import sys


root, hardware, artifacts, key = (Path(arg) for arg in sys.argv[1:])
scripts = Path(__file__).resolve().parent
assert root.is_dir() and (root / "etc/inittab").is_file()


def install(source, destination, mode):
    target = root / destination
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.is_symlink():
        target.unlink()
    shutil.copyfile(source, target)
    target.chmod(mode)


for directory in ("dev", "proc", "sys", "run", "tmp", "oem", "data", "userdata", "root",
                  "dev/pts", "dev/shm", "mnt", "media", "opt"):
    path = root / directory
    if path.is_symlink():
        path.unlink()
    path.mkdir(exist_ok=True, parents=True)

module = hardware / "rknpu098.ko"
library = hardware / "librknnmrt.so"
for file, sha in (
    (module, "30cb76a6e23c174589d603e0be98999e15826d80c664d8aaec8d8f91abc3c8ee"),
    (library, "632d0e505ca9c9d3da7037107a7cbc6a593b9b36007cdce600377c529484947e"),
):
    assert hashlib.sha256(file.read_bytes()).hexdigest() == sha
install(module, "lib/modules/5.10.160/extra/rknpu.ko", 0o644)
install(library, "usr/lib/chirpcanvas/librknnmrt.so", 0o644)
install(key, "usr/lib/chirpcanvas/public.pem", 0o644)
for name in ("ubi-write", "verify-signature"):
    install(artifacts / name, "usr/lib/chirpcanvas/" + name, 0o755)
install(scripts / "slotctl", "usr/lib/chirpcanvas/slotctl", 0o755)
entry = root / "usr/bin/chirp-slot"
if entry.is_symlink():
    entry.unlink()
entry.symlink_to("../lib/chirpcanvas/slotctl")

inittab = root / "etc/inittab"
contents = inittab.read_text()
assert contents.count("/bin/mount -o remount,rw /") == 1
inittab.write_text(contents.replace("/bin/mount -o remount,rw /", "/bin/mount -o remount,ro /"))
fstab = root / "etc/fstab"
lines = fstab.read_text().splitlines()
fstab.write_text("\n".join(
    "/dev/root\t/\tubifs\tro,noauto\t0\t0" if line.startswith("/dev/root") else line
    for line in lines
) + "\n")

init = root / "etc/init.d"
for name in ("S20linkmount", "S21appinit", "S99zzchirpcanvas", "S99luckfoxconfigload",
             "S99luckfoxcustomoverlay", "S99_auto_reboot"):
    (init / name).unlink(missing_ok=True)
for name in ("S20production-mounts", "S21production-npu", "S99production-app"):
    install(scripts / name, "etc/init.d/" + name, 0o755)
