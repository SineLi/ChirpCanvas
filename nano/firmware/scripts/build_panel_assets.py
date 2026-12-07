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
GLYPHS = "时 间 未 同 步 一 二 三 四 五 六 七 八 九 十 点 左 右 零 分 刻 半 日 出 落"
LABELS = "CHIRPCANVAS ABCDEF0123456789:"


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
    cjk = ImageFont.truetype(preview / "fonts/ZCOOLKuaiLe-Regular.ttf", 31)
    latin = ImageFont.truetype(preview / "fonts/Fredoka.ttf", 31)
    out = bytearray()
    for char in sorted(set(GLYPHS + LABELS)):
        canvas = Image.new("L", (32, 32))
        face = latin if char.isascii() else cjk
        left, top, right, bottom = face.getbbox(char)
        ImageDraw.Draw(canvas).text(((32 - right + left) // 2 - left, (32 - bottom + top) // 2 - top),
                                    char, font=face, fill=255)
        out.extend(struct.pack("<I", ord(char)))
        out.extend(np.packbits(np.asarray(canvas) >= 112).tobytes())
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
    for name in ("night", "sunrise", "blue", "dusk"):
        image = Image.open(args.preview / f"backgrounds/{name}.png").convert("RGB")
        assert image.size == (480, 720)
        pixels = nearest(np.asarray(image), ids, palette)
        backgrounds.extend(np.rot90(pixels, -1).tobytes())
    files["backgrounds.bin"] = bytes(backgrounds)

    sprites = bytearray()
    for species in range(256):
        bird = Image.open(args.preview / f"dithered-birds/{species:03}.png").convert("RGBA")
        bird.thumbnail((128, 136), Image.Resampling.NEAREST)
        source = np.asarray(bird)
        opaque = source[:, :, 3] >= 128
        assert opaque.any(), species
        canvas = np.full((136, 128), 255, dtype=np.uint8)
        sx, sy = (128 - bird.width) // 2, 136 - bird.height
        sprite = canvas[sy:sy + bird.height, sx:sx + bird.width]
        sprite[opaque] = nearest(source[:, :, :3][opaque], ids, palette)
        sprites.extend(canvas.T.tobytes())
    files["birds.bin"] = bytes(sprites)
    files["glyphs.bin"] = glyph_atlas(args.preview)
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
