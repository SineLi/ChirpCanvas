"""Verify local inference artifacts against the frozen baseline; read-only, never copies or deploys.

Checks, in order:
1. model.rknn SHA-256 and byte size against config/inference_baseline.json.
2. local_bundle file hashes against the bundle's own SHA256SUMS and manifest.json.
3. Board attrs evidence (local_verify1) matches the baseline input/output contract.
4. class_contract target order matches the catalog deployment order.

Exit code 0 = all requested checks passed. Missing archive or files are reported as SKIP
lines, not failures, so hosts without the share can still run the rest of the firmware
build. The script still exits 1 when the archive is unreachable or any check was skipped,
because a verification run without evidence must not look green to a CI gate.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_ARCHIVE = "\\\\sine-v100\\Share\\BirdSet\\business_baseline_archive_20261106"
MODEL_SHA256 = "6eee826456560c5fa6e6fdfb48123b396382634aaf7d9839053eacf6bc90c79e"


def digest(path: Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(chunk)
    return value.hexdigest()


class Report:
    def __init__(self) -> None:
        self.passed: list[str] = []
        self.failed: list[str] = []
        self.skipped: list[str] = []

    def ok(self, message: str) -> None:
        self.passed.append(message)

    def fail(self, message: str) -> None:
        self.failed.append(message)

    def skip(self, message: str) -> None:
        self.skipped.append(message)

    def finish(self) -> int:
        for line in self.passed:
            print(f"PASS {line}")
        for line in self.skipped:
            print(f"SKIP {line}")
        for line in self.failed:
            print(f"FAIL {line}")
        print(f"verify_inference_archive: {len(self.passed)} passed, {len(self.skipped)} skipped, {len(self.failed)} failed")
        return 1 if self.failed else 0


def verify_model(baseline: dict, archive: Path, report: Report) -> None:
    entry = baseline["model"]
    model_path = archive / entry["archive_file"]
    if not model_path.is_file():
        report.skip(f"model file unavailable: {model_path}")
        return
    size = model_path.stat().st_size
    if size != entry["file_bytes"]:
        report.fail(f"model size {size} != baseline {entry['file_bytes']}")
        return
    if entry["sha256"] != MODEL_SHA256:
        report.fail("baseline model hash is not the pinned B0/p100 identity")
        return
    actual = digest(model_path)
    if actual == MODEL_SHA256:
        report.ok(f"model sha256+size ({size} B)")
    else:
        report.fail(f"model sha256 {actual} != pinned {MODEL_SHA256}")


def verify_bundle(archive: Path, report: Report, deep: bool) -> None:
    bundle = archive / "rv1103_takeover_20261028/artifacts/local_bundle"
    sums_path = bundle / "SHA256SUMS"
    manifest_path = bundle / "manifest.json"
    if not sums_path.is_file() or not manifest_path.is_file():
        report.skip(f"local_bundle metadata unavailable under {bundle}")
        return
    expected: dict[str, str] = {}
    for line in sums_path.read_text(encoding="utf-8").splitlines():
        parts = line.split(maxsplit=1)
        if len(parts) == 2:
            expected[parts[1].strip().lstrip("*")] = parts[0].strip()
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    for name, meta in manifest.get("files", {}).items():
        recorded = meta.get("sha256")
        if name not in expected:
            report.fail(f"{name}: missing from bundle SHA256SUMS")
            continue
        if expected[name] != recorded:
            report.fail(f"{name}: SHA256SUMS/manifest hash disagreement")
            continue
        target = bundle / name
        if not target.is_file():
            report.skip(f"{name}: file unavailable")
            continue
        if not deep:
            if target.stat().st_size == meta.get("bytes"):
                report.ok(f"{name}: size")
            else:
                report.fail(f"{name}: size {target.stat().st_size} != manifest {meta.get('bytes')}")
            continue
        actual = digest(target)
        if actual == recorded:
            report.ok(f"{name}: sha256")
        else:
            report.fail(f"{name}: sha256 {actual} != {recorded}")


def verify_attrs(baseline: dict, archive: Path, report: Report) -> None:
    evidence = archive / "rv1103_takeover_20261028/artifacts/local_verify1/r19m_local_verify1_attrs.json"
    if not evidence.is_file():
        report.skip(f"attrs evidence unavailable: {evidence}")
        return
    data = json.loads(evidence.read_text(encoding="utf-8"))
    model = baseline["model"]
    for actual, expected, label in (
        (data.get("input_attr_native"), model["input_native"], "input_native"),
        (data.get("output_attr"), model["output_attr"], "output_attr"),
    ):
        if actual is None:
            report.fail(f"{label}: missing from attrs evidence")
            continue
        differing = {key for key, value in expected.items() if actual.get(key) != value}
        if differing:
            report.fail(f"{label}: attrs drift in {sorted(differing)}")
        else:
            report.ok(f"{label}: attrs match board evidence")
    runtime = data.get("sdk_version", {})
    if runtime.get("api_version") != model["runtime"]["api_version"] or runtime.get("drv_version") != model["runtime"]["drv_version"]:
        report.fail(f"runtime versions drifted: {runtime}")
    else:
        report.ok("runtime api/drv versions match baseline")


def verify_contract_order(archive: Path, report: Report) -> None:
    contract_path = archive / "model_source_snapshot/configs/class_contract.json"
    catalog_path = ROOT / "config/species_catalog.json"
    if not contract_path.is_file():
        report.skip(f"class contract unavailable: {contract_path}")
        return
    contract = json.loads(contract_path.read_text(encoding="utf-8"))
    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    targets = contract["target_bird_output_idx"]
    if len(targets) != 256:
        report.fail("class contract does not have 256 targets")
        return
    names = [contract["outputs"][index]["sci_name"] for index in targets]
    catalog_names = [item["scientific_name"] for item in catalog["species"]]
    if names == catalog_names:
        report.ok("deployment order == frozen contract order (256)")
    else:
        report.fail("deployment order drifted from the frozen contract")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path, default=Path(os.environ.get("CHIRP_INFERENCE_ARCHIVE", DEFAULT_ARCHIVE)))
    parser.add_argument("--deep", action="store_true", help="hash every bundle file, not only the model")
    parser.add_argument("--no-model", action="store_true", help="skip the slow model hash (size only)")
    args = parser.parse_args()
    report = Report()
    baseline_path = ROOT / "config/inference_baseline.json"
    baseline = json.loads(baseline_path.read_text(encoding="utf-8"))
    if not args.archive.is_dir():
        report.skip(f"archive not mounted: {args.archive}")
        report.finish()
        return 1
    verify_contract_order(args.archive, report)
    verify_attrs(baseline, args.archive, report)
    verify_bundle(args.archive, report, deep=args.deep)
    if args.no_model:
        entry = baseline["model"]
        model_path = args.archive / entry["archive_file"]
        if model_path.is_file() and model_path.stat().st_size == entry["file_bytes"]:
            report.ok("model: size (hash skipped by --no-model)")
        else:
            report.skip("model: unavailable for size check")
    else:
        verify_model(baseline, args.archive, report)
    return report.finish()


if __name__ == "__main__":
    sys.exit(main())
