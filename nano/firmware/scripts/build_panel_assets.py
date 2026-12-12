#!/usr/bin/env python3
"""Package the RV1103 3.7-inch first-board artwork and tested ColorQual LUTs."""
import argparse
import csv
from hashlib import sha256
from io import StringIO
import json
from pathlib import Path
import struct
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

import numpy as np
from PIL import Image, ImageDraw, ImageFont
import qrcode


LUT_NAMES = ("full_clear", "qual_phase1", "qual_phase2", "qual_phase3",
             "hold_phase1", "hold_phase2", "hold_phase3")
GLYPHS = "时间未同步一二三四五六七八九十点刻半日出落年月刚过大概快要到设备用扫码或输入配对，·"
DATE_GLYPHS = (
    "正冬腊闰初廿"
    "小寒大寒立春雨水惊蛰春分清明谷雨立夏小满芒种夏至"
    "小暑大暑立秋处暑白露秋分寒露霜降立冬小雪大雪冬至"
)
LABELS = " ABCDEFIP0123456789:ChirpCanvas-WSY"
SKIES = ("night", "dawn", "sunrise", "blue", "sunset", "dusk")
INK = (
    ("efece4", "120b1a"), ("f3f5fa", "16223d"), ("faf4ec", "3b2030"),
    ("f6f9fc", "1c3252"), ("faf4ec", "3b2030"), ("f3f5fa", "16223d"),
)
LIGHT = (
    ((.58, .64, .83), (.01, .02, .05)), ((.80, .85, .96), (.01, .02, .04)),
    ((1.03, .95, .81), (.03, .01, 0)), ((1, 1, 1), (0, 0, 0)),
    ((1.03, .86, .72), (.04, .01, 0)), ((.76, .75, .89), (.01, .01, .04)),
)
FIRMWARE = Path(__file__).resolve().parents[1]
FIELD_SPRITE_HEADER = b"CHIRPB\x02\0"
SPRITE_WIDTHS = {"medium": 120, "small": 96}
SPRITE_RECORD = struct.Struct("<IHH")


def nearest(colors, ids, palette):
    shape = colors.shape[:-1]
    flat = colors.reshape(-1, 3).astype(np.int32)
    out = np.empty(len(flat), dtype=np.uint8)
    for start in range(0, len(flat), 16384):
        block = flat[start:start + 16384]
        error = ((block[:, None] - palette[None]) ** 2).sum(axis=-1)
        out[start:start + len(block)] = ids[error.argmin(axis=1)]
    return out.reshape(shape)


def calibrated_palette(csv_bytes):
    rows = csv.DictReader(StringIO(csv_bytes.decode("utf-8")))
    colors = {int(row["recipe_id_decimal"]): bytes.fromhex(row["gamma_00_11_rgb_hex"].lstrip("#"))
              for row in rows}
    colors[0] = b"\0\0\0"
    assert len(colors) == 49 and all(i >> 3 != 3 and i & 7 != 5 for i in colors)
    ids = np.array(sorted(colors), dtype=np.uint8)
    return ids, np.array([tuple(colors[i]) for i in ids], dtype=np.int32)


def sprite_bytes(bird, ids, palette):
    source = np.asarray(bird)
    opaque = source[:, :, 3] >= 128
    assert opaque.any() and 0 < bird.width <= 240 and 0 < bird.height <= 360
    sprite = np.full(opaque.shape, 255, dtype=np.uint8)
    sprite[opaque] = nearest(source[:, :, :3][opaque], ids, palette)
    return sprite.T.tobytes()


def field_portrait(path, width, dither_palette):
    with Image.open(path) as original:
        bird = original.convert("RGBA")
    alpha = bird.getchannel("A")
    assert set(np.unique(np.asarray(alpha))) == {0, 255}, path
    bird = bird.crop(alpha.getbbox())
    height = round(bird.height * width / bird.width)
    bird = bird.resize((width, height), Image.Resampling.LANCZOS)
    alpha = bird.getchannel("A").point(lambda pixel: 255 if pixel >= 128 else 0)
    color = bird.convert("RGB").quantize(palette=dither_palette, dither=Image.Dither.FLOYDSTEINBERG).convert("RGB")
    color.putalpha(alpha)
    return color.crop(alpha.getbbox())


def apply_field_catalog(files):
    ids, palette = calibrated_palette(files["palette.csv"])
    dither_palette = Image.new("P", (1, 1))
    dither_palette.putpalette(palette.astype(np.uint8).tobytes())
    labels = json.loads((FIRMWARE / "config/field_rolling_labels.json").read_bytes())["species"]
    replacements = {entry["deployment_index"]: entry for entry in labels if entry["contract_output_idx"] is None}
    source_sprites = files["birds.bin"]
    index = list(SPRITE_RECORD.iter_unpack(files["bird_index.bin"]))
    assert len(index) == len(labels) == 256
    sprites = bytearray(FIELD_SPRITE_HEADER)
    updated_index = bytearray()
    for species, (offset, width, height) in enumerate(index):
        entry = replacements.get(species)
        if entry is None:
            assert 0 < width <= 240 and 0 < height <= 360 and offset + width * height <= len(source_sprites)
            pixels = source_sprites[offset:offset + width * height]
        elif entry["artwork_available"]:
            bird = field_portrait(FIRMWARE / entry["artwork_source_relative"],
                                  SPRITE_WIDTHS[entry["size_class"]], dither_palette)
            width, height = bird.size
            pixels = sprite_bytes(bird, ids, palette)
        else:
            # Keep the index record readable by older renderers. The duplicate
            # parrotbill output owns no display slot or visible pixels.
            width, height, pixels = 1, 1, b"\xff"
        updated_index.extend(SPRITE_RECORD.pack(len(sprites), width, height))
        sprites.extend(pixels)
    files["birds.bin"] = bytes(sprites)
    files["bird_index.bin"] = bytes(updated_index)


def glyph_atlas(preview):
    cjk = ImageFont.truetype(preview / "fonts/ZCOOLKuaiLe-Regular.ttf", 64)
    numerals = ImageFont.truetype(preview / "fonts/Fredoka.ttf", 64)
    numerals.set_variation_by_axes([460])
    digit_width = max(int(round(numerals.getlength(n))) for n in "0123456789")
    out = bytearray()
    for char in sorted(set(GLYPHS + DATE_GLYPHS + LABELS)):
        canvas = Image.new("L", (64, 64))
        face = numerals if char in "0123456789:" else cjk
        left, _, _, _ = face.getbbox(char, anchor="ls")
        advance = digit_width if char.isdigit() else int(round(face.getlength(char)))
        # The numerals share one advance. Position actual ink inside each
        # advance from its width so the whole line can be centered optically.
        ImageDraw.Draw(canvas).text((-left, 54), char, font=face, fill=255, anchor="ls")
        mask = np.asarray(canvas) >= 112
        columns = np.flatnonzero(mask.any(axis=0))
        width = int(columns[-1] - columns[0] + 1) if columns.size else 0
        bitmap = np.zeros((64, 64), dtype=bool)
        if width:
            bitmap[:, :width] = mask[:, columns[0]:columns[-1] + 1]
        out.extend(struct.pack("<IBB", ord(char), width, min(64, advance)))
        out.extend(np.packbits(bitmap).tobytes())
    return bytes(out)


def qr_template():
    class FunctionModules(qrcode.QRCode):
        def map_data(self, data, mask_pattern):
            # Keep QR function modules from the versioned library. The target
            # writes byte-mode data and error correction into the marked cells.
            pass

    qr = FunctionModules(version=4, error_correction=qrcode.constants.ERROR_CORRECT_M)
    qr.makeImpl(False, 0)
    out = bytes(2 if cell is None else int(cell) for row in qr.modules for cell in row)
    assert len(out) == 33 * 33 and out.count(2) == 807
    return out


def build(args):
    palette_csv = args.palette.read_bytes().replace(b"\r\n", b"\n")
    ids, palette = calibrated_palette(palette_csv)
    files = {f"{name}.bin": (args.luts / f"{name}.bin").read_bytes() for name in LUT_NAMES}
    assert all(len(lut) == 799 for lut in files.values())
    # A=3 holds phases 1/2 and B=5 holds phase 3. The common group is
    # disabled each time. Phase 3 must preserve the ordinary code 3 group.
    for phase, group in ((1, 359), (2, 359), (3, 535)):
        expected = bytearray(files[f"qual_phase{phase}.bin"])
        for start in (7, group):
            expected[start:start + 88] = b"\xff" * 88
        assert expected == files[f"hold_phase{phase}.bin"]

    backgrounds = bytearray()
    for name in SKIES:
        image = Image.open(args.preview / f"backgrounds/{name}.png").convert("RGB")
        assert image.size == (480, 720)
        pixels = nearest(np.asarray(image), ids, palette)
        backgrounds.extend(np.rot90(pixels, -1).tobytes())
    files["backgrounds.bin"] = bytes(backgrounds)

    sprites, sprite_index = bytearray(), bytearray()
    for species in range(256):
        with Image.open(args.preview / f"dithered-birds/{species:03}.png") as image:
            bird = image.convert("RGBA")
        sprite_index.extend(SPRITE_RECORD.pack(len(sprites), bird.width, bird.height))
        sprites.extend(sprite_bytes(bird, ids, palette))
    files["birds.bin"] = bytes(sprites)
    files["bird_index.bin"] = bytes(sprite_index)

    base_colors = np.zeros((64, 3), dtype=np.int32)
    base_colors[ids] = palette
    ambient = bytearray()
    for name, (multiply, add) in zip(SKIES, LIGHT):
        light = base_colors * np.array(multiply) + np.array(add) * 255
        for large in (False, True):
            brightness = .93 if large and name in ("dawn", "dusk", "night") else 1
            ambient.extend(nearest(np.clip(light * brightness, 0, 255), ids, palette).tobytes())
    files["bird_light.bin"] = bytes(ambient)
    inks = np.array([[tuple(bytes.fromhex(color)) for color in ("ffffff", *pair)] for pair in INK])
    files["ink.bin"] = nearest(inks, ids, palette).tobytes()
    files["glyphs.bin"] = glyph_atlas(args.preview)
    for license_name in ("Fredoka-OFL.txt", "ZCOOLKuaiLe-OFL.txt"):
        files[license_name] = (args.preview / "fonts" / license_name).read_bytes()
    files["qr.bin"] = qr_template()
    files["palette.csv"] = palette_csv

    # Preserve the exact 65% line-art frame used in the bench test.
    zero = np.frombuffer(args.zero.read_bytes(), dtype=np.uint8)
    assert zero.size == 172800 and np.isin(zero, [0x00, 0x01, 0x10, 0x11]).all()
    files["zero.bin"] = zero.tobytes()
    return files


def write_archive(path, files):
    files["SHA256SUMS"] = "".join(f"{sha256(data).hexdigest()}  {name}\n"
                                 for name, data in sorted(files.items())).encode("ascii")

    path.parent.mkdir(parents=True, exist_ok=True)
    with ZipFile(path, "w", compression=ZIP_DEFLATED, compresslevel=9) as archive:
        for name, data in sorted(files.items()):
            entry = ZipInfo(name)
            entry.compress_type = ZIP_DEFLATED
            archive.writestr(entry, data)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--base", type=Path, help="Replace only the field-catalog sprites in a checked panel archive")
    bench_inputs = ("preview", "palette", "luts", "zero")
    for name in bench_inputs:
        parser.add_argument(f"--{name}", type=Path)
    args = parser.parse_args()
    bench = [getattr(args, name) for name in bench_inputs]
    if args.base and not any(bench):
        with ZipFile(args.base) as archive:
            files = {name: archive.read(name) for name in archive.namelist()}
        expected = {name: digest for digest, name in
                    (line.split() for line in files.pop("SHA256SUMS").decode("ascii").splitlines())}
        if expected != {name: sha256(data).hexdigest() for name, data in files.items()}:
            parser.error("base archive does not match SHA256SUMS")
    elif not args.base and all(bench):
        files = build(args)
    else:
        parser.error("specify --base or all of --preview, --palette, --luts and --zero")
    apply_field_catalog(files)
    write_archive(args.output, files)


if __name__ == "__main__":
    main()
