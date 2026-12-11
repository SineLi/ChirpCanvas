from hashlib import sha256
from pathlib import Path
import unittest
from zipfile import ZipFile


class PanelAssetsTest(unittest.TestCase):
    def test_deployable_pack_contains_calendar_glyphs(self):
        archive = Path(__file__).resolve().parent.parent / 'panel_assets/first-board.zip'
        with ZipFile(archive) as assets:
            entries = assets.read('SHA256SUMS').decode('ascii').splitlines()
            manifest = {name: digest for digest, name in (line.split() for line in entries)}
            self.assertEqual(set(assets.namelist()), set(manifest) | {'SHA256SUMS'})
            for name, digest in manifest.items():
                self.assertEqual(sha256(assets.read(name)).hexdigest(), digest, name)
            atlas = assets.read('glyphs.bin')

        # Each atlas entry is a little-endian code point, width, advance and a 64x64 bitmap.
        stride = 4 + 2 + 64 * 64 // 8
        self.assertEqual(len(atlas) % stride, 0)
        available = {chr(int.from_bytes(atlas[offset:offset + 4], 'little'))
                     for offset in range(0, len(atlas), stride)}
        required = set('0123456789月日·正冬腊闰初廿一二三四五六七八九十'
                       '小寒大寒立春雨水惊蛰春分清明谷雨立夏小满芒种夏至'
                       '小暑大暑立秋处暑白露秋分寒露霜降立冬小雪大雪冬至')
        self.assertEqual(required - available, set(), 'Calendar text must render with the shipped atlas')
        self.assertTrue(set('ChirpCanvas-FE02') <= available, 'Pairing must display the device name')
