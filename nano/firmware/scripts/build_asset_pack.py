"""Build the factory asset pack from processed approved artworks.

Copies each deployment index's processed PNG into build/asset_pack/ under its
deployment index name and writes manifest.csv lines `index,size_class,bytes,
path`. Sources stay untouched; no model or artwork enters Git.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WORKSPACE = ROOT.parents[1]
SIZE_LETTER = {"small": "s", "medium": "m", "large": "l"}


def digest(path: Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(chunk)
    return value.hexdigest()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-root", type=Path, default=WORKSPACE / "Artworks" / "审核通过-后处理")
    parser.add_argument("--output", type=Path, default=ROOT / "build" / "asset_pack")
    args = parser.parse_args()

    catalog = json.loads((ROOT / "config/species_catalog.json").read_text(encoding="utf-8"))
    species = catalog["species"]
    if len(species) != 256:
        raise SystemExit("catalog must hold exactly 256 deployment identities")
    args.output.mkdir(parents=True, exist_ok=True)
    manifest_lines = []
    total_bytes = 0
    hashes = {}
    for item in species:
        index = item["deployment_index"]
        if not item["artwork_available"]:
            raise SystemExit(f"deployment index {index} has no processed artwork")
        source = args.source_root / item["artwork_source_relative"]
        if not source.is_file():
            raise SystemExit(f"missing processed artwork for index {index}: {source}")
        target = args.output / f"bird_{index:03d}.png"
        shutil.copyfile(source, target)
        size = target.stat().st_size
        total_bytes += size
        hashes[index] = digest(target)
        manifest_lines.append(f"{index},{SIZE_LETTER[item['size_class']]},{size},bird_{index:03d}.png")
    manifest = args.output / "manifest.csv"
    manifest.write_text("\n".join(manifest_lines) + "\n", encoding="utf-8", newline="\n")
    (args.output / "SHA256SUMS").write_text(
        "\n".join(f"{hashes[i]}  bird_{i:03d}.png" for i in range(256)) + "\n",
        encoding="utf-8", newline="\n")
    print(f"asset pack: 256 files, {total_bytes} bytes, manifest + SHA256SUMS in {args.output}")


if __name__ == "__main__":
    main()
