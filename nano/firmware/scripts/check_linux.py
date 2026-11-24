"""Run Linux core tests/demo directly with GCC when CMake is not installed."""
import argparse
from pathlib import Path
import platform
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


def run(args: list[str]) -> None:
    print("+ " + " ".join(args), flush=True)
    subprocess.run(args, cwd=ROOT, check=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sanitizers", action="store_true")
    args = parser.parse_args()
    if platform.system() != "Linux":
        raise SystemExit("Use scripts/dev.py on Windows; this entry point is for Linux/WSL")
    build = ROOT / "build" / ("linux-sanitizers" if args.sanitizers else "linux-direct")
    build.mkdir(parents=True, exist_ok=True)
    common = ["g++", "-std=c++17", "-Wall", "-Wextra", "-Wpedantic", "-Wconversion", "-Wshadow",
              "-finput-charset=UTF-8", "-fexec-charset=UTF-8", "-Iinclude", "-Igenerated", "-g"]
    if args.sanitizers:
        common += ["-fsanitize=address,undefined", "-fno-omit-frame-pointer"]
    sources = ["src/activity.cpp", "src/fuzzy_clock.cpp", "src/refresh_scheduler.cpp"]
    for main_file, name in [("tests/core_tests.cpp", "chirp_core_tests"), ("app/sim_main.cpp", "chirpcanvas_sim")]:
        run(common + sources + [main_file, "-o", str(build / name)])
        run([str(build / name)])
    run([sys.executable, "-m", "unittest", "discover", "-s", "tests", "-p", "test_*.py"])
    run([sys.executable, "scripts/validate_catalog.py"])


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)

