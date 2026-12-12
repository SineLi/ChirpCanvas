"""Check that the PWA's entry point and manifest work under the Pages project path."""
import json
from html.parser import HTMLParser
from pathlib import Path
import sys
from urllib.parse import urljoin


class EntryPage(HTMLParser):
    def __init__(self):
        super().__init__()
        self.base = None
        self.manifest = None
        self.scripts = []

    def handle_starttag(self, tag, attributes):
        attrs = dict(attributes)
        if tag == "base":
            self.base = attrs.get("href")
        elif tag == "link" and attrs.get("rel") == "manifest":
            self.manifest = attrs.get("href")
        elif tag == "script" and attrs.get("src"):
            self.scripts.append(attrs["src"])


def main():
    root = Path(sys.argv[1])
    prefix = sys.argv[2]
    page = EntryPage()
    page.feed((root / "index.html").read_text(encoding="utf-8"))
    assert page.base == prefix, page.base
    assert page.manifest and "flutter_bootstrap.js" in page.scripts
    for reference in (page.manifest, *page.scripts):
        resolved = urljoin(prefix, reference)
        assert resolved.startswith(prefix) and (root / resolved[len(prefix):]).is_file(), reference
    manifest_url = urljoin(prefix, page.manifest)
    manifest = json.loads((root / manifest_url[len(prefix):]).read_text(encoding="utf-8"))
    for key in ("id", "scope", "start_url"):
        assert urljoin(manifest_url, manifest[key]) == prefix, key
    for icon in manifest["icons"]:
        path = urljoin(manifest_url, icon["src"])
        assert path.startswith(prefix) and (root / path[len(prefix):]).is_file(), path
    assert (root / "main.dart.js").is_file()
    print(f"Verified PWA entry point, manifest and assets under {prefix}")


if __name__ == "__main__":
    main()
