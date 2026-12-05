"""Sync App/tool/dongniao_ids.json from 懂鸟's published AviList taxonomy.

The App links each deployment species to its 懂鸟 encyclopedia page by numeric
ID. Those IDs cannot be derived from names, so keep a checked-in snapshot for
offline generation of App/lib/bird_presentations.g.dart.
"""

import json
from pathlib import Path
import urllib.request

AVILIST_URL = "https://dongniao.com/tools/avilist.2025.js"
ROOT = Path(__file__).resolve().parents[2]
CATALOG_PATH = ROOT / "nano/firmware/config/species_catalog.json"
TARGET_PATH = ROOT / "App/tool/dongniao_ids.json"


def load_species(text: str) -> list[list[str]]:
    """Flatten the AviList JS payload into [name_zh, name_en, scientific, id] rows."""
    prefix, separator, payload = text.partition("=")
    if not separator or "speciesData" not in prefix:
        raise ValueError("Unexpected AviList payload")
    orders = json.loads(payload.strip().rstrip(";"))
    species: list[list[str]] = []
    for order in orders:
        for family in order[1]:
            for genus in family[1]:
                species.extend(genus[1])
    if not species or any(len(row) != 4 for row in species):
        raise ValueError("Unexpected AviList species rows")
    return species


def is_deleted(row: list[str]) -> bool:
    return row[0].startswith("*") or row[1].startswith("*")


def resolve(
    row: dict,
    by_scientific: dict[str, list[str]],
    by_chinese: dict[str, list[list[str]]],
    by_english: dict[str, list[list[str]]],
) -> list[str]:
    """Find the current AviList row for a deployment species.

    AviList marks merged or retired names with a leading '*'. When the catalog
    still uses such a name, follow the Chinese name, then the English name, to
    the single surviving species.
    """
    scientific_name = row["scientific_name"].strip()
    exact = by_scientific.get(scientific_name.lower())
    if exact is not None and not is_deleted(exact):
        return exact

    for key, index in (
        ("common_name_zh", "中文名"),
        ("model_common_name", "英文名"),
    ):
        name = row[key].strip()
        lookup = by_chinese if key == "common_name_zh" else by_english
        candidates = [
            candidate for candidate in lookup.get(name, []) if not is_deleted(candidate)
        ]
        if len(candidates) == 1:
            return candidates[0]
        if len(candidates) > 1:
            ids = ", ".join(candidate[3] for candidate in candidates)
            raise ValueError(f"Ambiguous {index} '{name}' for {scientific_name}: {ids}")

    raise ValueError(
        f"No current AviList entry for {row['deployment_index']}: {scientific_name}"
    )


def main() -> None:
    request = urllib.request.Request(
        AVILIST_URL, headers={"User-Agent": "ChirpCanvas/App tooling"}
    )
    with urllib.request.urlopen(request, timeout=60) as response:
        species_rows = load_species(response.read().decode("utf-8"))

    by_scientific: dict[str, list[str]] = {}
    by_chinese: dict[str, list[list[str]]] = {}
    by_english: dict[str, list[list[str]]] = {}
    for row in species_rows:
        by_scientific.setdefault(row[2].strip().lower(), row)
        by_chinese.setdefault(row[0].strip(), []).append(row)
        by_english.setdefault(row[1].strip(), []).append(row)

    catalog = json.loads(CATALOG_PATH.read_text(encoding="utf-8"))
    species = sorted(catalog["species"], key=lambda row: row["deployment_index"])
    if [row["deployment_index"] for row in species] != list(range(len(species))):
        raise ValueError("Firmware deployment indexes must be unique and contiguous")

    ids: dict[str, int] = {}
    remapped: list[str] = []
    for row in species:
        match = resolve(row, by_scientific, by_chinese, by_english)
        ids[row["scientific_name"]] = int(match[3])
        if match[2] != row["scientific_name"]:
            remapped.append(
                f"{row['deployment_index']} {row['common_name_zh']}: "
                f"{row['scientific_name']} -> {match[2]} ({match[3]})"
            )
    if len(ids) != len(species):
        raise ValueError("Deployment scientific names must be unique")
    if len(set(ids.values())) != len(ids):
        raise ValueError("懂鸟 IDs must be unique across deployment species")

    target = {
        "source": AVILIST_URL,
        "taxonomy": "AviList 2025",
        "ids": ids,
    }
    TARGET_PATH.write_text(
        json.dumps(target, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
        newline="\n",
    )
    print(f"Generated {TARGET_PATH.relative_to(ROOT)}: {len(ids)} species")
    for line in remapped:
        print("Remapped", line)


if __name__ == "__main__":
    main()
