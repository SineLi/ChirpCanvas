"""Check the catalog and generated C++ identities, plus the artwork manifest if present."""
import argparse
import csv
import json
from pathlib import Path
from import_catalog import MODEL_SHA256, ROOT, WORKSPACE, digest, render_header


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--with-artwork", action="store_true", help="Require the local artwork manifest and files")
    args = parser.parse_args()
    catalog = json.loads((ROOT / "config/species_catalog.json").read_text(encoding="utf-8"))
    baseline = json.loads((ROOT / "config/inference_baseline.json").read_text(encoding="utf-8"))
    manifest = WORKSPACE / "Artworks/审核通过-后处理/manifest.csv"
    assert catalog["model_sha256"] == baseline["model"]["sha256"] == MODEL_SHA256
    assert len(catalog["species"]) == 256
    assert [item["deployment_index"] for item in catalog["species"]] == list(range(256))
    assert len({item["scientific_name"] for item in catalog["species"]}) == 256
    assert (ROOT / "generated/species_catalog.hpp").read_text(encoding="utf-8") == render_header(catalog["species"])
    if not manifest.is_file():
        if args.with_artwork:
            parser.error(f"Artwork manifest not found: {manifest}")
        print("Catalog integrity passed: 256 ordered identities. Artwork files are absent from this checkout.")
        return
    assert digest(manifest) == catalog["provenance"]["artwork_manifest_sha256"], "Artwork manifest changed; regenerate catalog"
    with manifest.open(encoding="utf-8-sig", newline="") as stream:
        rows = {row["scientific_name"]: row for row in csv.DictReader(stream)}
    for item in catalog["species"]:
        assert item["artwork_available"] == (item["scientific_name"] in rows)
        if item["artwork_available"]:
            assert (manifest.parent / item["artwork_source_relative"]).is_file()
    print("Catalog integrity passed: 256 ordered identities and matching local artwork metadata")


if __name__ == "__main__":
    main()

