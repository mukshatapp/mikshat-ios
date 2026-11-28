"""Contracts for the generated shared electric-line drawing rules."""

from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/kothic/src"))
import drules


class MapDetailStylesTests(unittest.TestCase):
    def test_electric_lines_exist_in_every_family_theme_and_supported_scale(self):
        for family in ("default", "outdoors", "vehicle"):
            names, variants = drules.load_all(ROOT / f"data/drules_{family}.bin")
            self.assertEqual(names, ["light", "dark"])
            for theme, container in zip(names, variants):
                classes = {feature.name: feature for feature in container.cont}
                for category in ("power-line", "power-minor_line"):
                    for scale in range(6, 21):
                        with self.subTest(family=family, theme=theme, category=category, scale=scale):
                            elements = [element for element in classes[category].element
                                        if element.scale == scale]
                            self.assertTrue(any(line.width > 0 for element in elements for line in element.lines))

    def test_reserve_fill_names_and_boundaries_remain_available_in_source_rules(self):
        for family in ("default", "outdoors", "vehicle"):
            _, variants = drules.load_all(ROOT / f"data/drules_{family}.bin")
            for container in variants:
                classes = {feature.name: feature for feature in container.cont}
                for category in ("boundary-national_park", "boundary-protected_area", "leisure-nature_reserve"):
                    previous_width = 0
                    for scale in (6, 9, 12, 15, 19):
                        elements = [element for element in classes[category].element
                                    if element.scale == scale and not element.apply_if]
                        self.assertTrue(any(element.area._is_set() for element in elements))
                        self.assertTrue(any(element.caption._is_set() for element in elements))
                        width = max(line.width for element in elements for line in element.lines)
                        self.assertGreaterEqual(width, previous_width)
                        previous_width = width


if __name__ == "__main__":
    unittest.main()
