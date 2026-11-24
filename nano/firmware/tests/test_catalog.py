import copy
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from import_catalog import MODEL_SHA256, build_catalog, render_header


class CatalogContractTests(unittest.TestCase):
    def setUp(self):
        self.contract = {"n_outputs": 258, "target_bird_output_idx": list(range(2, 258)),
                         "outputs": [{"output_idx": i, "original_birdnet_idx": i + 100,
                                      "sci_name": f"Species {i}", "com_name": f"Bird {i}",
                                      "class": "Aves" if i >= 2 else "Insecta", "is_target_bird": i >= 2}
                                     for i in range(258)]}
        self.baseline = {"model": {"sha256": MODEL_SHA256, "outputs": 256}}
        self.rows = [{"scientific_name": "Species 2", "common_name": "测试鸟", "rank": "999",
                      "category": "tall", "output": "大鸟/bird.png"}]

    def test_deployment_order_is_not_artwork_rank_or_full_contract_index(self):
        species = build_catalog(self.contract, self.baseline, self.rows)
        self.assertEqual(species[0]["deployment_index"], 0)
        self.assertEqual(species[0]["contract_output_idx"], 2)
        self.assertEqual(species[0]["artwork_rank"], "999")
        self.assertEqual(species[0]["size_class"], "large")
        self.assertTrue(species[0]["artwork_available"])
        self.assertFalse(species[1]["artwork_available"])
        self.assertIn('{0, "Species 2", {true, SizeClass::Large}}', render_header(species))

    def test_preserves_frozen_target_order(self):
        self.contract["target_bird_output_idx"].reverse()
        self.assertEqual(build_catalog(self.contract, self.baseline, self.rows)[0]["contract_output_idx"], 257)

    def test_rejects_different_model(self):
        self.baseline["model"]["sha256"] = "0" * 64
        with self.assertRaises(ValueError):
            build_catalog(self.contract, self.baseline, self.rows)

    def test_rejects_nonbird_duplicate_and_invalid_targets(self):
        for replacement in (0, 3, 258):
            contract = copy.deepcopy(self.contract)
            contract["target_bird_output_idx"][0] = replacement
            with self.subTest(replacement=replacement), self.assertRaises(ValueError):
                build_catalog(contract, self.baseline, self.rows)

    def test_rejects_duplicate_unknown_and_unsafe_artwork(self):
        bad_rows = [self.rows * 2,
                    [dict(self.rows[0], category="huge")],
                    [dict(self.rows[0], output="../outside.png")],
                    [dict(self.rows[0], output="C:/outside.png")],
                    [dict(self.rows[0], scientific_name="Unknown bird")]]
        for rows in bad_rows:
            with self.subTest(rows=rows), self.assertRaises(ValueError):
                build_catalog(self.contract, self.baseline, rows)


if __name__ == "__main__":
    unittest.main()

