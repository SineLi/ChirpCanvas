import csv
from hashlib import sha256
from io import StringIO
import json
from pathlib import Path
import struct
import unittest
from zipfile import ZipFile

FIRMWARE = Path(__file__).resolve().parents[1]
ARCHIVE = FIRMWARE / 'panel_assets/first-board.zip'


class PanelAssetsTest(unittest.TestCase):
    def test_deployable_pack_contains_calendar_glyphs(self):
        with ZipFile(ARCHIVE) as assets:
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

    def test_field_catalog_has_five_visible_replacement_sprites(self):
        expected = {52: 'medium', 54: 'small', 186: 'medium', 191: 'small', 221: 'small'}
        labels = json.loads((FIRMWARE / 'config/field_rolling_labels.json').read_bytes())['species']
        replacements = {entry['deployment_index']: entry for entry in labels if entry['contract_output_idx'] is None}
        self.assertEqual(set(replacements), set(expected) | {205})
        with ZipFile(ARCHIVE) as assets:
            sprites = assets.read('birds.bin')
            index = list(struct.iter_unpack('<IHH', assets.read('bird_index.bin')))
            palette = csv.DictReader(StringIO(assets.read('palette.csv').decode('utf-8')))
            recipes = {int(row['recipe_id_decimal']) for row in palette} | {0, 255}
        self.assertEqual(sprites[:8], b'CHIRPB\x02\0')
        self.assertEqual(len(index), len(labels))
        offset = 8
        for species, (start, width, height) in enumerate(index):
            self.assertEqual(start, offset, species)
            self.assertGreater(width * height, 0, species)
            offset += width * height
            pixels = sprites[start:offset]
            if species == 205:
                self.assertFalse(replacements[205]['artwork_available'])
                self.assertEqual((width, height, pixels), (1, 1, b'\xff'))
            elif species in expected:
                label = replacements[species]
                self.assertEqual(label['size_class'], expected[species])
                self.assertTrue(label['artwork_available'])
                self.assertTrue((FIRMWARE / label['artwork_source_relative']).is_file())
                self.assertGreater(len(set(pixels) - {255}), 1, species)
                self.assertIn(255, pixels, species)
                self.assertLessEqual(set(pixels), recipes, species)
        self.assertEqual(offset, len(sprites))
