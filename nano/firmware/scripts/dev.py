"""Native CMake build entry point. No package installs, board connections, or deployment."""
import argparse
from pathlib import Path
import platform
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


def run(args: list[str]) -> None:
    print("+ " + " ".join(args), flush=True)
    subprocess.run(args, cwd=ROOT, check=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["configure", "build", "test", "demo", "all"], nargs="?", default="all")
    args = parser.parse_args()
    windows = platform.system() == "Windows"
    preset = "host-mingw" if windows else "host-linux"
    build = ROOT / "build" / preset
    cmake = shutil.which("cmake")
    if not cmake:
        raise SystemExit("CMake >=3.21 required. On an existing Linux GCC host, scripts/check_linux.py can run the core checks without CMake.")
    if not shutil.which("g++"):
        raise SystemExit("g++ with C++17 support required")
    if args.action in ("configure", "all") or not (build / "CMakeCache.txt").exists():
        run([cmake, "--preset", preset, f"-DPython3_EXECUTABLE={sys.executable}"])
    if args.action in ("build", "test", "demo", "all"):
        run([cmake, "--build", str(build), "--parallel", "4"])
    if args.action in ("test", "all"):
        ctest = Path(cmake).with_name("ctest.exe" if windows else "ctest")
        run([str(ctest), "--test-dir", str(build), "--output-on-failure"])
    if args.action in ("demo", "all"):
        run([str(build / ("chirpcanvas_sim.exe" if windows else "chirpcanvas_sim"))])


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)

