"""Generate App/lib/bird_presentations.g.dart for all 256 deployment species.

懂鸟 encyclopedia IDs come from App/tool/dongniao_ids.json, a snapshot of the
official AviList taxonomy.
"""

from collections import Counter
import csv
import json
from pathlib import Path
import re
from urllib.parse import urlparse

DEFAULT_EXTENSION = "jpg"
DEFAULT_LICENSE = "CC BY 4.0"
DEFAULT_LICENSE_URL = "https://creativecommons.org/licenses/by/4.0/"

LICENSE_LABELS = {
    "cc0": "CC0 1.0",
    "cc-by": "CC BY 4.0",
    "cc-by-sa": "CC BY-SA 4.0",
    "cc-by-nc": "CC BY-NC 4.0",
    "cc-by-nc-sa": "CC BY-NC-SA 4.0",
}

# 手工核对过的 4 个重点物种：保留双图与主题配色，懂鸟 ID 与 AviList 快照交叉核对。
MANUAL_PRESENTATIONS = {
    14: {
        "dongniao_id": 3334,
        "photos": [
            {"id": 163772236, "author": "Alexis Lours", "extension": "jpg"},
            {"id": 163772175, "author": "Alexis Lours", "extension": "jpg"},
        ],
        "tint": "Color(0xffdcebe9)",
        "marker_color": "Color(0xff315da0)",
    },
    211: {
        "dongniao_id": 7199,
        "photos": [
            {"id": 30951212, "author": "Sam Kieschnick", "extension": "jpeg"},
            {"id": 30951215, "author": "Sam Kieschnick", "extension": "jpeg"},
        ],
        "tint": "Color(0xfff7e9db)",
        "marker_color": "Color(0xffae4735)",
    },
    212: {
        "dongniao_id": 7201,
        "photos": [
            {"id": 329427285, "author": "Kalvin Chan", "extension": "jpg"},
            {"id": 426347288, "author": "Jiao Sun (孙娇)", "extension": "jpg"},
        ],
        "tint": "Color(0xffe3ebd5)",
        "marker_color": "Color(0xff19624b)",
    },
    255: {
        "dongniao_id": 10892,
        "photos": [
            {"id": 267693518, "author": "tlaloc27", "extension": "jpg"},
            {"id": 470601689, "author": "Millie Basden", "extension": "jpeg"},
        ],
        "tint": "Color(0xffe4ecda)",
        "marker_color": "Color(0xff8c6008)",
    },
}

_COPYRIGHT_AUTHOR_RE = re.compile(r"^\s*(?:\(c\)|©)\s*([^,]+)", re.IGNORECASE)
_UPLOADED_BY_RE = re.compile(r"uploaded by\s+(.+?)\s*$", re.IGNORECASE)


def dart_string(value: str) -> str:
    """Format a Python string as an escaped single-quoted Dart string literal."""
    escaped = (
        value.replace("\\", "\\\\")
        .replace("'", "\\'")
        .replace("$", "\\$")
        .replace("\n", "\\n")
        .replace("\r", "\\r")
    )
    return f"'{escaped}'"


def extract_extension(photo_url: str) -> str:
    """Extract the lowercase file extension from photo_url, defaulting to jpg."""
    path = urlparse(photo_url.strip()).path
    if "." in path:
        ext = path.rsplit(".", 1)[-1].lower()
        if ext in {"jpg", "jpeg", "png", "webp"}:
            return ext
    return DEFAULT_EXTENSION


def extract_author(creator: str, attribution: str) -> str:
    """Resolve photographer attribution with fallback from attribution text."""
    author = creator.strip()
    if author:
        return author
    attr = attribution.strip()
    match = _COPYRIGHT_AUTHOR_RE.match(attr)
    if match:
        candidate = match.group(1).strip()
        if candidate:
            return candidate
    match = _UPLOADED_BY_RE.search(attr)
    if match:
        candidate = match.group(1).strip()
        if candidate:
            return candidate
    return "iNaturalist 贡献者"


def format_photo(photo: dict) -> str:
    """Render a BirdPhoto constructor call."""
    args = [str(photo["id"]), dart_string(photo["author"])]
    extension = photo.get("extension", DEFAULT_EXTENSION)
    license_label = photo.get("license", DEFAULT_LICENSE)
    license_url = photo.get("license_url", DEFAULT_LICENSE_URL)
    if extension != DEFAULT_EXTENSION:
        args.append(f"extension: {dart_string(extension)}")
    if license_label != DEFAULT_LICENSE:
        args.append(f"license: {dart_string(license_label)}")
    if license_url != DEFAULT_LICENSE_URL:
        args.append(f"licenseUrl: {dart_string(license_url)}")
    return f"BirdPhoto({', '.join(args)})"


def load_csv_by_scientific_name(csv_path: Path) -> dict[str, dict[str, str]]:
    """Load verified photo metadata indexed by scientific_name."""
    with csv_path.open("r", encoding="utf-8-sig", newline="") as handle:
        rows = list(csv.DictReader(handle))
    by_name: dict[str, dict[str, str]] = {}
    for row in rows:
        sci = row["scientific_name"].strip()
        if not sci:
            raise ValueError("CSV row has empty scientific_name")
        if sci in by_name:
            raise ValueError(f"Duplicate scientific_name in CSV: {sci}")
        by_name[sci] = row
    return by_name


def main() -> None:
    root = Path(__file__).resolve().parents[2]
    catalog_path = root / "nano/firmware/config/species_catalog.json"
    csv_path = root / "Artworks/待处理/照片来源与版权.csv"
    target_path = root / "App/lib/bird_presentations.g.dart"

    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    species_rows = sorted(catalog["species"], key=lambda row: row["deployment_index"])
    if [row["deployment_index"] for row in species_rows] != list(range(len(species_rows))):
        raise ValueError("Firmware deployment indexes must be unique and contiguous")

    csv_by_sci = load_csv_by_scientific_name(csv_path)

    dongniao_path = root / "App/tool/dongniao_ids.json"
    dongniao_payload = json.loads(dongniao_path.read_text(encoding="utf-8"))
    dongniao_ids = {
        name: int(value) for name, value in dongniao_payload["ids"].items()
    }
    catalog_names = {row["scientific_name"] for row in species_rows}
    if set(dongniao_ids) != catalog_names:
        missing = sorted(catalog_names - set(dongniao_ids))
        extra = sorted(set(dongniao_ids) - catalog_names)
        raise ValueError(
            f"dongniao_ids.json must match the deployment catalog; "
            f"missing={missing}, extra={extra}"
        )

    license_counts: Counter[str] = Counter()
    ext_counts: Counter[str] = Counter()
    photo_count = 0

    lines = [
        "// Generated by App/tool/generate_bird_presentations.py.",
        "part of 'bird_catalog.dart';",
        "",
        "const _presentations = <int, _BirdPresentation>{",
    ]

    for row in species_rows:
        idx = row["deployment_index"]
        sci = row["scientific_name"]
        dongniao_id = dongniao_ids[sci]

        if idx in MANUAL_PRESENTATIONS:
            manual = MANUAL_PRESENTATIONS[idx]
            if manual["dongniao_id"] != dongniao_id:
                raise ValueError(
                    f"Dongniao ID mismatch for {idx} {sci}: "
                    f"manual {manual['dongniao_id']} vs AviList {dongniao_id}"
                )
            tint = manual["tint"]
            marker_color = manual["marker_color"]
            photos = manual["photos"]
        else:
            csv_row = csv_by_sci.get(sci)
            if csv_row is None:
                raise ValueError(f"Missing photo metadata in CSV for {idx}: {sci}")
            license_code = csv_row["license"].strip().lower()
            if license_code not in LICENSE_LABELS:
                raise ValueError(f"Unsupported license '{license_code}' for {sci}")
            license_label = LICENSE_LABELS[license_code]
            license_url = csv_row["license_url"].strip()
            if not license_url:
                raise ValueError(f"Empty license_url for {sci}")
            photos = [
                {
                    "id": int(csv_row["photo_id"]),
                    "author": extract_author(csv_row["creator"], csv_row["attribution"]),
                    "extension": extract_extension(csv_row["photo_url"]),
                    "license": license_label,
                    "license_url": license_url,
                }
            ]
            tint = "null"
            marker_color = "null"

        for photo in photos:
            photo_count += 1
            license_counts[photo.get("license", DEFAULT_LICENSE)] += 1
            ext_counts[photo.get("extension", DEFAULT_EXTENSION)] += 1

        lines.extend(
            [
                f"  {idx}: _BirdPresentation(",
                f"    {dongniao_id},",
                "    [",
                *[f"      {format_photo(photo)}," for photo in photos],
                "    ],",
                f"    {tint},",
                f"    {marker_color},",
                "  ),",
            ]
        )

    lines.extend(["};", ""])
    target_path.write_text("\n".join(lines), encoding="utf-8", newline="\n")

    print(
        f"Generated {target_path.relative_to(root)}: "
        f"{len(species_rows)} species, {photo_count} photos, "
        f"{len(dongniao_ids)} dongniao IDs"
    )
    print("Licenses:", dict(sorted(license_counts.items())))
    print("Extensions:", dict(sorted(ext_counts.items())))


if __name__ == "__main__":
    main()
