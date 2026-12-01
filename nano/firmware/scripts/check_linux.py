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
              "-finput-charset=UTF-8", "-fexec-charset=UTF-8", "-Iinclude", "-Igenerated",
              "-Isrc/frontend", "-g", "-pthread"]
    if args.sanitizers:
        common += ["-fsanitize=address,undefined", "-fno-omit-frame-pointer"]
    sources = ["src/activity.cpp", "src/fuzzy_clock.cpp", "src/refresh_scheduler.cpp"]
    run(common + sources + ["tests/core_tests.cpp", "-o", str(build / "chirp_core_tests")])
    run([str(build / "chirp_core_tests")])
    infer_sources = sources + ["src/inference_worker.cpp", "src/sha256.cpp"]
    # -x c keeps the vendored frontend compiled as C (g++ would mangle its names).
    run(common + infer_sources + ["-x", "c", "src/frontend/integer_frontend.c", "-x", "c++",
                                  "tests/inference_tests.cpp", "-o", str(build / "chirp_inference_tests")])
    run([str(build / "chirp_inference_tests")])
    device_sources = sources + [
        "src/asset_pack.cpp", "src/config_store.cpp", "src/crc.cpp", "src/device_core.cpp",
        "src/device_time.cpp", "src/detection_log.cpp", "src/hit_log.cpp", "src/inference_worker.cpp",
        "src/location.cpp", "src/recognition_plan.cpp", "src/sha256.cpp", "src/sun_times.cpp"]
    config_sources = sources + [
        "src/config_store.cpp", "src/crc.cpp", "src/device_time.cpp",
        "src/location.cpp", "src/recognition_plan.cpp", "src/sun_times.cpp"]
    run(common + config_sources + ["tests/config_tests.cpp", "-o", str(build / "chirp_config_tests")])
    run([str(build / "chirp_config_tests")])
    log_sources = sources + ["src/config_store.cpp", "src/crc.cpp", "src/detection_log.cpp"]
    run(common + log_sources + ["tests/log_tests.cpp", "-o", str(build / "chirp_log_tests")])
    run([str(build / "chirp_log_tests")])
    run(common + device_sources + ["tests/integration_tests.cpp", "-o", str(build / "chirp_integration_tests")])
    run([str(build / "chirp_integration_tests")])
    link_sources = sources + [
        "src/asset_pack.cpp", "src/binding.cpp", "src/config_store.cpp", "src/crc.cpp",
        "src/device_core.cpp", "src/device_time.cpp", "src/detection_log.cpp",
        "src/factory_reset.cpp", "src/hit_log.cpp", "src/inference_worker.cpp", "src/location.cpp",
        "src/protocol.cpp", "src/recognition_plan.cpp", "src/session.cpp",
        "src/sha256.cpp", "src/sun_times.cpp", "src/transport.cpp"]
    run(common + link_sources + ["-x", "c", "src/frontend/integer_frontend.c", "-x", "c++",
                                 "tests/link_tests.cpp", "-o", str(build / "chirp_link_tests")])
    run([str(build / "chirp_link_tests")])
    runtime_sources = link_sources + ["src/device_runtime.cpp", "src/hit_log_writer.cpp"]
    for main_file, name in [("tests/runtime_tests.cpp", "chirp_runtime_tests"),
                            ("tests/hit_log_writer_tests.cpp", "chirp_hit_log_writer_tests"),
                            ("app/sim_main.cpp", "chirpcanvas_sim")]:
        run(common + runtime_sources + [main_file, "-o", str(build / name)])
        run([str(build / name)])
    run([sys.executable, "-m", "unittest", "discover", "-s", "tests", "-p", "test_*.py"])
    run([sys.executable, "scripts/validate_catalog.py"])


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)

