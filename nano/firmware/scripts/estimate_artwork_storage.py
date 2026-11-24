"""Measure width-limited sprite storage without writing or replacing source images.

The RGB222 probe is only a reproducible 64-colour compression experiment, not
the final panel palette or a visual-quality acceptance result.
"""
from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import csv
import hashlib
import json
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
WORKSPACE = ROOT.parents[1]
NOMINAL = {"small": (1312, 1199), "medium": (1084, 1451),
           "large": (1024, 1536), "tall": (1024, 1536)}


def encode_row(row: bytes) -> bytes:
    """PackBits-style packets, max 128 pixels; high bit means repeated run."""
    result = bytearray()
    i = 0
    while i < len(row):
        repeat = 1
        while i + repeat < len(row) and repeat < 128 and row[i + repeat] == row[i]:
            repeat += 1
        if repeat >= 3:
            result.extend((0x80 | (repeat - 1), row[i]))
            i += repeat
            continue
        start = i
        i += repeat
        while i < len(row) and i - start < 128:
            repeat = 1
            while i + repeat < len(row) and repeat < 128 and row[i + repeat] == row[i]:
                repeat += 1
            if repeat >= 3:
                break
            i += min(repeat, 128 - (i - start))
        result.append(i - start - 1)
        result.extend(row[start:i])
    return bytes(result)


def decode_row(data: bytes) -> bytes:
    output = bytearray()
    i = 0
    while i < len(data):
        token = data[i]
        i += 1
        count = (token & 127) + 1
        if token & 128:
            output.extend(bytes((data[i],)) * count)
            i += 1
        else:
            output.extend(data[i:i + count])
            i += count
    return bytes(output)


def colour_probe(rgba: bytes) -> bytes:
    """Global RGB222 indices 0..63, transparent=255; alpha threshold 128."""
    levels = tuple((value * 3 + 127) // 255 for value in range(256))
    return bytes(255 if rgba[i + 3] < 128 else
                 (levels[rgba[i]] << 4) | (levels[rgba[i + 1]] << 2) | levels[rgba[i + 2]]
                 for i in range(0, len(rgba), 4))


def measure(manifest: Path, width: int) -> dict:
    with manifest.open(encoding="utf-8-sig", newline="") as stream:
        rows = list(csv.DictReader(stream))
    names = [row["scientific_name"] for row in rows]
    if len(rows) != 256 or len(set(names)) != 256:
        raise ValueError("This estimate requires the 256 unique approved species")
    files = list(manifest.parent.rglob("*.png"))
    by_name = {path.name: path for path in files}
    if len(files) != len(by_name):
        raise ValueError("Ambiguous duplicate PNG filenames")
    groups = defaultdict(list)
    assets = []
    for row in rows:
        source = by_name[row["file"]]
        with Image.open(source) as image:
            original = image.size
            height = max(1, round(original[1] * width / original[0]))
            resized = image.convert("RGBA").resize((width, height), Image.Resampling.NEAREST)
        indices = colour_probe(resized.tobytes())
        rle_payload = 0
        for y in range(height):
            line = indices[y * width:(y + 1) * width]
            encoded = encode_row(line)
            if decode_row(encoded) != line:
                raise RuntimeError("Row codec round-trip failed")
            rle_payload += len(encoded)
        category = row["category"]
        nw, nh = NOMINAL[category]
        normalized_height = max(1, round(nh * width / nw))
        item = {
            "scientific_name": row["scientific_name"], "category": category,
            "source_relative": source.relative_to(manifest.parent).as_posix(),
            "source_size": list(original), "target_size": [width, height],
            "normalized_three_size_target": [width, normalized_height],
            "source_png_bytes": source.stat().st_size,
            "pixels": width * height,
            "rgba8888_bytes": width * height * 4,
            "rgb565_with_1bit_alpha_bytes": width * height * 2 + ((width + 7) // 8) * height,
            "packed_6bit_with_1bit_alpha_bytes": ((width * 6 + 7) // 8 + (width + 7) // 8) * height,
            "indexed8_bytes": width * height,
            "indexed8_with_header_bytes": width * height + 32,
            "row_rle_payload_bytes": rle_payload,
            "row_rle_with_header_index_bytes": rle_payload + (height + 1) * 4 + 32,
            "normalized_three_size_indexed8_bytes": width * normalized_height,
        }
        assets.append(item)
        groups[category].append(item)
    total_fields = [key for key in assets[0] if key.endswith("_bytes") or key == "pixels"]
    totals = {key: sum(item[key] for item in assets) for key in total_fields}
    # Example pack layout: 16-byte global header, 16-byte entry/asset, 64*RGB palette.
    pack_metadata = 16 + len(assets) * 16 + 64 * 3
    totals["indexed8_pack_bytes"] = totals["indexed8_with_header_bytes"] + pack_metadata
    totals["row_rle_pack_bytes"] = totals["row_rle_with_header_index_bytes"] + pack_metadata
    return {
        "schema": "chirpcanvas_artwork_storage_estimate/1", "width": width,
        "source_manifest": str(manifest.resolve()),
        "source_manifest_sha256": hashlib.sha256(manifest.read_bytes()).hexdigest(),
        "count": len(assets), "rounding": "nearest integer height; nearest-neighbour resampling",
        "probe_palette": "RGB222 (64 colours) plus transparent=255, alpha threshold=128; NOT final panel palette",
        "notes": ["Source images were not changed; no converted images were saved.",
                  "Raw format sizes are exact for these dimensions; row codec sizes are measured for this palette probe.",
                  "Pack metadata is an example container budget, not an implemented runtime format.",
                  "PNG filesystem allocation, NAND/UBI overhead, backgrounds, fonts and logs are excluded from bird totals.",
                  "The normalized three-size alternative is a dimension-only estimate, not a newly generated approved set."],
        "totals_bytes": totals,
        "totals_mib": {key: round(value / 1048576, 4) for key, value in totals.items() if key != "pixels"},
        "categories": {
            key: {"count": len(items),
                  "target_sizes": dict(Counter(f"{i['target_size'][0]}x{i['target_size'][1]}" for i in items)),
                  "indexed8_bytes": sum(i["indexed8_bytes"] for i in items),
                  "normalized_target": items[0]["normalized_three_size_target"]}
            for key, items in groups.items()},
        "assets": assets,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=WORKSPACE / "Artworks/审核通过/manifest.csv")
    parser.add_argument("--width", type=int, default=160)
    parser.add_argument("--output", type=Path, default=ROOT / "build/storage/artworks-width160.json")
    args = parser.parse_args()
    if args.width < 1:
        parser.error("--width must be positive")
    report = measure(args.manifest, args.width)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({key: report[key] for key in ["count", "width", "totals_mib", "categories"]}, ensure_ascii=False, indent=2))
    print(f"Detailed report: {args.output.resolve()}")


if __name__ == "__main__":
    main()
