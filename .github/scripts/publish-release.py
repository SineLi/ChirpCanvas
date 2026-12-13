"""Create or update a draft GitHub Release with verified Android APKs."""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

EXPECTED_ABIS = ("armeabi-v7a", "arm64-v8a", "x86_64")
API_ROOT = "https://api.github.com"
UPLOAD_ROOT = "https://uploads.github.com"
API_VERSION = "2022-11-28"


def read_pubspec_version(pubspec_path: Path) -> tuple[str, str]:
    text = pubspec_path.read_text(encoding="utf-8")
    match = re.search(r"^version:\s*([0-9]+\.[0-9]+\.[0-9]+)(?:\+([0-9]+))?\s*$", text, re.MULTILINE)
    if not match:
        raise RuntimeError(f"Could not parse version from {pubspec_path}")
    semver = match.group(1)
    build = match.group(2)
    full_version = f"{semver}+{build}" if build else semver
    return semver, full_version


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def load_and_verify_assets(assets_dir: Path, semver: str) -> tuple[list[Path], list[tuple[str, str]]]:
    checksum_file = assets_dir / "SHA256SUMS.txt"
    if not checksum_file.is_file():
        raise RuntimeError(f"Missing checksum file: {checksum_file}")

    recorded: dict[str, str] = {}
    for raw_line in checksum_file.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line:
            continue
        match = re.match(r"^([0-9a-f]{64})\s+(.+)$", line)
        if not match:
            raise RuntimeError(f"Invalid SHA256SUMS line: {raw_line!r}")
        recorded[match.group(2)] = match.group(1)

    expected_names = [f"ChirpCanvas-{semver}-{abi}.apk" for abi in EXPECTED_ABIS]
    if set(recorded.keys()) != set(expected_names):
        raise RuntimeError(
            f"SHA256SUMS.txt entries {sorted(recorded.keys())} do not match expected {sorted(expected_names)}"
        )

    asset_paths: list[Path] = []
    verified_rows: list[tuple[str, str]] = []
    for name in expected_names:
        apk_path = assets_dir / name
        if not apk_path.is_file():
            raise RuntimeError(f"Missing signed APK: {apk_path}")
        actual = sha256_file(apk_path)
        if actual != recorded[name]:
            raise RuntimeError(f"SHA-256 mismatch for {name}: expected {recorded[name]}, got {actual}")
        asset_paths.append(apk_path)
        verified_rows.append((name, actual))

    asset_paths.append(checksum_file)
    return asset_paths, verified_rows


def build_release_notes(
    tag: str,
    full_version: str,
    commit: str,
    pages_url: str,
    checksums: list[tuple[str, str]],
) -> str:
    short_commit = commit[:7]
    lines = [
        f"## ChirpCanvas {tag}",
        "",
        f"- **App 版本**：`{full_version}`",
        f"- **Tag / Commit**：`{tag}` (`{short_commit}`)",
    ]
    if pages_url:
        lines.append(f"- **Web (GitHub Pages)**：{pages_url}")
    lines.extend(
        [
            "",
            "### Android 正式签名 APK",
            "",
            "| 文件 | SHA-256 |",
            "| --- | --- |",
        ]
    )
    for name, digest in checksums:
        lines.append(f"| `{name}` | `{digest}` |")
    lines.extend(
        [
            "",
            "附件包含上述三个 ABI 的正式签名 Release APK 及 `SHA256SUMS.txt` 校验文件。",
            "",
            "### HarmonyOS",
            "",
            "HarmonyOS `.app` 由本机打包、签名、验签后上传 AppGallery Connect，不包含在云端自动发布附件中。",
            "",
        ]
    )
    return "\n".join(lines)


def api_request(
    token: str,
    method: str,
    url: str,
    payload: dict | None = None,
    raw_bytes: bytes | None = None,
    content_type: str | None = None,
    timeout: int = 60,
) -> tuple[object | None, dict[str, str]]:
    headers = {
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": API_VERSION,
        "User-Agent": "chirpcanvas-release-workflow",
    }
    data: bytes | None = None
    if payload is not None:
        data = json.dumps(payload).encode("utf-8")
        headers["Content-Type"] = "application/json; charset=utf-8"
    elif raw_bytes is not None:
        data = raw_bytes
        headers["Content-Type"] = content_type or "application/octet-stream"
        headers["Content-Length"] = str(len(raw_bytes))

    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = resp.read()
            resp_headers = {k.lower(): v for k, v in resp.headers.items()}
            if not body:
                return None, resp_headers
            return json.loads(body.decode("utf-8")), resp_headers
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"GitHub API {method} {url} failed with HTTP {exc.code}: {detail}") from exc


def list_all_releases(token: str, repo: str) -> list[dict]:
    releases: list[dict] = []
    next_url: str | None = f"{API_ROOT}/repos/{repo}/releases?per_page=100"
    while next_url:
        data, headers = api_request(token, "GET", next_url)
        if not isinstance(data, list):
            raise RuntimeError(f"Unexpected releases response: {type(data)}")
        releases.extend(data)
        next_url = None
        link_header = headers.get("link", "")
        for part in link_header.split(","):
            match = re.match(r'\s*<([^>]+)>\s*;\s*rel="next"\s*$', part)
            if match:
                next_url = match.group(1)
                break
    return releases


def upload_asset(token: str, repo: str, release_id: int, asset_path: Path) -> None:
    encoded_name = urllib.parse.quote(asset_path.name, safe="")
    url = f"{UPLOAD_ROOT}/repos/{repo}/releases/{release_id}/assets?name={encoded_name}"
    content_type = (
        "application/vnd.android.package-archive"
        if asset_path.suffix.lower() == ".apk"
        else "text/plain; charset=utf-8"
    )
    api_request(
        token,
        "POST",
        url,
        raw_bytes=asset_path.read_bytes(),
        content_type=content_type,
        timeout=180,
    )
    print(f"Uploaded asset {asset_path.name}")


def main() -> None:
    token = os.environ["GH_TOKEN"]
    repo = os.environ["GITHUB_REPOSITORY"]
    tag = os.environ["RELEASE_TAG"]
    commit = os.environ["RELEASE_COMMIT"]
    pages_url = os.environ.get("PAGES_URL", "").strip()
    assets_dir = Path(os.environ.get("ASSETS_DIR", "release-assets"))
    pubspec_path = Path(os.environ.get("PUBSPEC_PATH", "App/pubspec.yaml"))

    semver, full_version = read_pubspec_version(pubspec_path)
    asset_paths, checksums = load_and_verify_assets(assets_dir, semver)
    title = f"ChirpCanvas {tag}"
    body = build_release_notes(tag, full_version, commit, pages_url, checksums)

    matches = [r for r in list_all_releases(token, repo) if r.get("tag_name") == tag]
    published = [r for r in matches if not r.get("draft")]
    if published:
        raise RuntimeError(f"Release {tag} is already published ({published[0].get('html_url')}); refusing to overwrite.")

    if matches:
        existing = matches[0]
        release_id = int(existing["id"])
        release, _ = api_request(
            token,
            "PATCH",
            f"{API_ROOT}/repos/{repo}/releases/{release_id}",
            payload={
                "tag_name": tag,
                "target_commitish": commit,
                "name": title,
                "body": body,
                "draft": True,
            },
        )
        assert isinstance(release, dict)
        existing_assets = {a["name"]: int(a["id"]) for a in existing.get("assets", [])}
        for path in asset_paths:
            if path.name in existing_assets:
                api_request(token, "DELETE", f"{API_ROOT}/repos/{repo}/releases/assets/{existing_assets[path.name]}")
                print(f"Replaced existing draft asset {path.name}")
        print(f"Updated draft release {tag} (id={release_id})")
    else:
        release, _ = api_request(
            token,
            "POST",
            f"{API_ROOT}/repos/{repo}/releases",
            payload={
                "tag_name": tag,
                "target_commitish": commit,
                "name": title,
                "body": body,
                "draft": True,
                "prerelease": False,
            },
        )
        assert isinstance(release, dict)
        release_id = int(release["id"])
        print(f"Created draft release {tag} (id={release_id})")

    for path in asset_paths:
        upload_asset(token, repo, release_id, path)

    html_url = release.get("html_url", "")
    print(f"Draft release ready: {html_url}")
    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_path:
        with Path(summary_path).open("a", encoding="utf-8") as summary:
            summary.write(f"### Draft Release Ready\n\n")
            summary.write(f"- Tag: `{tag}`\n")
            summary.write(f"- App version: `{full_version}`\n")
            if pages_url:
                summary.write(f"- GitHub Pages: {pages_url}\n")
            if html_url:
                summary.write(f"- Draft Release: {html_url}\n")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"::error::{exc}", file=sys.stderr)
        sys.exit(1)
