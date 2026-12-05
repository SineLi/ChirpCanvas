"""Rasterize Artworks/bird-logos/10-hoopoe-logo.svg and generate all App icons."""

from __future__ import annotations

import os
import subprocess
import tempfile
from pathlib import Path

from PIL import Image

EDGE_CANDIDATES = [
    Path(r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"),
    Path(r"C:\Program Files\Microsoft\Edge\Application\msedge.exe"),
    Path(r"C:\Program Files\Google\Chrome\Application\chrome.exe"),
]


def find_browser() -> Path:
    for candidate in EDGE_CANDIDATES:
        if candidate.is_file():
            return candidate
    raise FileNotFoundError("Could not find Edge or Chrome to rasterize SVG")


def render_master_png(svg_path: Path, size: int = 1024) -> Image.Image:
    browser = find_browser()
    svg_text = svg_path.read_text(encoding="utf-8")
    with tempfile.TemporaryDirectory() as tmp:
        tmp_dir = Path(tmp)
        html_path = tmp_dir / "icon.html"
        png_path = tmp_dir / "master.png"
        user_data = tmp_dir / "profile"
        html_path.write_text(
            f"""<!doctype html>
<html>
<head>
<meta charset="utf-8">
<style>
html, body {{ margin: 0; padding: 0; width: {size}px; height: {size}px; overflow: hidden; background: #e6ecf2; }}
svg {{ display: block; width: {size}px; height: {size}px; }}
</style>
</head>
<body>
{svg_text}
</body>
</html>
""",
            encoding="utf-8",
        )
        cmd = [
            str(browser),
            "--headless=new",
            "--disable-gpu",
            "--no-sandbox",
            "--hide-scrollbars",
            "--force-device-scale-factor=1",
            f"--window-size={size},{size}",
            f"--user-data-dir={user_data}",
            f"--screenshot={png_path}",
            html_path.as_uri(),
        ]
        subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if not png_path.is_file():
            raise RuntimeError(f"Browser did not create screenshot at {png_path}")
        with Image.open(png_path) as raw:
            if raw.size != (size, size):
                raise RuntimeError(f"Expected {size}x{size}, got {raw.size}")
            # Convert to opaque RGB on #e6ecf2 background so iOS and store icons stay non-alpha.
            rgb = Image.new("RGB", (size, size), (0xE6, 0xEC, 0xF2))
            rgba = raw.convert("RGBA")
            rgb.paste(rgba, mask=rgba.split()[3])
            return rgb


def save_resized(master: Image.Image, target: Path, width: int, height: int) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    if (width, height) == master.size:
        resized = master.copy()
    else:
        resized = master.resize((width, height), Image.Resampling.LANCZOS)
    resized.save(target, format="PNG", optimize=True)
    print(f"Wrote {target} ({width}x{height})")


def main() -> None:
    root = Path(__file__).resolve().parents[2]
    svg_path = root / "Artworks/bird-logos/10-hoopoe-logo.svg"
    app_dir = root / "App"
    master = render_master_png(svg_path, 1024)

    # Verify edge pixel is the expected #e6ecf2 logo backdrop (no white browser border).
    corner = master.getpixel((0, 0))
    if any(abs(a - b) > 3 for a, b in zip(corner, (0xE6, 0xEC, 0xF2))):
        raise RuntimeError(f"Unexpected corner color {corner}, expected ~(230, 236, 242)")

    fixed_targets = [
        (app_dir / "assets/app_icon.png", 512, 512),
        (app_dir / "android/app/src/main/res/mipmap-mdpi/ic_launcher.png", 48, 48),
        (app_dir / "android/app/src/main/res/mipmap-hdpi/ic_launcher.png", 72, 72),
        (app_dir / "android/app/src/main/res/mipmap-xhdpi/ic_launcher.png", 96, 96),
        (app_dir / "android/app/src/main/res/mipmap-xxhdpi/ic_launcher.png", 144, 144),
        (app_dir / "android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png", 192, 192),
        (app_dir / "web/favicon.png", 64, 64),
        (app_dir / "web/icons/icon-192.png", 192, 192),
        (app_dir / "web/icons/icon-1024.png", 1024, 1024),
        (app_dir / "ohos/AppScope/resources/base/media/app_icon.png", 512, 512),
        (app_dir / "ohos/entry/src/main/resources/base/media/icon.png", 512, 512),
    ]
    for path, w, h in fixed_targets:
        save_resized(master, path, w, h)

    ios_dir = app_dir / "ios/Runner/Assets.xcassets/AppIcon.appiconset"
    for icon_path in sorted(ios_dir.glob("Icon-App-*.png")):
        with Image.open(icon_path) as existing:
            w, h = existing.size
        save_resized(master, icon_path, w, h)


if __name__ == "__main__":
    main()
