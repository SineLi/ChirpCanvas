"""Report available build tools; does not install or alter host/system configuration."""
import argparse
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    tools = {}
    for name in ["cmake", "g++", "gcc", "mingw32-make" if os.name == "nt" else "make"]:
        path = shutil.which(name)
        version = None
        if path:
            result = subprocess.run([path, "--version"], capture_output=True, text=True, errors="replace", timeout=10)
            version = (result.stdout or result.stderr).splitlines()[0]
        tools[name] = {"path": path, "version": version}
    compiler_root = os.environ.get("CHIRP_RV_TOOLCHAIN_ROOT")
    cross = Path(compiler_root) / "bin/arm-rockchip830-linux-uclibcgnueabihf-g++" if compiler_root else None
    report = {"host": platform.platform(), "python": sys.version.split()[0], "tools": tools,
              "rv1103": {"configured_root": compiler_root, "compiler_exists": bool(cross and cross.is_file()),
                         "board_execution_verified": False},
              "notes": ["Native tests need no model, board, BLE SDK, Flutter, or screen driver.",
                        "Cross compilation requires the historical Linux-hosted armhf/uclibc toolchain."]}
    content = json.dumps(report, ensure_ascii=False, indent=2) + "\n"
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(content, encoding="utf-8")
    print(content)


if __name__ == "__main__":
    main()
