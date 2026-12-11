#!/usr/bin/env python3
"""Package the RV1103 3.7-inch first-board artwork and tested ColorQual LUTs."""
import argparse
import csv
from hashlib import sha256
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
LABELS = " ABCDEFIP0123456789:ChirpCanvas-"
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


def nearest(colors, ids, palette):
    shape = colors.shape[:-1]
    flat = colors.reshape(-1, 3).astype(np.int32)
    out = np.empty(len(flat), dtype=np.uint8)
    for start in range(0, len(flat), 16384):
        block = flat[start:start + 16384]
        error = ((block[:, None] - palette[None]) ** 2).sum(axis=-1)
        out[start:start + len(block)] = ids[error.argmin(axis=1)]
    return out.reshape(shape)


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
    with args.palette.open(encoding="utf-8") as source:
        colors = {int(row["recipe_id_decimal"]): bytes.fromhex(row["gamma_00_11_rgb_hex"].lstrip("#"))
                  for row in csv.DictReader(source)}
    colors[0] = b"\0\0\0"
    ids = np.array(sorted(colors), dtype=np.uint8)
    assert len(ids) == 49 and all(i >> 3 != 3 and i & 7 != 5 for i in colors)
    palette = np.array([tuple(colors[i]) for i in ids], dtype=np.int32)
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
        bird = Image.open(args.preview / f"dithered-birds/{species:03}.png").convert("RGBA")
        source = np.asarray(bird)
        opaque = source[:, :, 3] >= 128
        assert opaque.any(), species
        assert 0 < bird.width <= 240 and 0 < bird.height <= 360, species
        sprite = np.full(opaque.shape, 255, dtype=np.uint8)
        sprite[opaque] = nearest(source[:, :, :3][opaque], ids, palette)
        sprite_index.extend(struct.pack("<IHH", len(sprites), bird.width, bird.height))
        sprites.extend(sprite.T.tobytes())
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
    files["palette.csv"] = args.palette.read_bytes().replace(b"\r\n", b"\n")

    # Preserve the exact 65% line-art frame used in the bench test.
    zero = np.frombuffer(args.zero.read_bytes(), dtype=np.uint8)
    assert zero.size == 172800 and np.isin(zero, [0x00, 0x01, 0x10, 0x11]).all()
    files["zero.bin"] = zero.tobytes()
    files["SHA256SUMS"] = "".join(f"{sha256(data).hexdigest()}  {name}\n"
                                 for name, data in sorted(files.items())).encode("ascii")

    args.output.parent.mkdir(parents=True, exist_ok=True)
    with ZipFile(args.output, "w", compression=ZIP_DEFLATED, compresslevel=9) as archive:
        for name, data in sorted(files.items()):
            entry = ZipInfo(name)
            entry.compress_type = ZIP_DEFLATED
            archive.writestr(entry, data)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("preview", "palette", "luts", "zero", "output"):
        parser.add_argument(f"--{name}", type=Path, required=True)
    build(parser.parse_args())


if __name__ == "__main__":
    main()
