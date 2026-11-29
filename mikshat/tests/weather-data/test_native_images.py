import base64
import importlib.util
from pathlib import Path
import tempfile
import unittest


SPEC = importlib.util.spec_from_file_location("weather_native_images", Path(__file__).with_name("collect-native-images.py"))
IMAGES = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(IMAGES)
PNG = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+j1c8AAAAASUVORK5CYII="
)


class WeatherNativeImageTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        for name in IMAGES.EXPECTED_IMAGES:
            (self.root / name).write_bytes(PNG)

    def test_complete_native_viewport_and_24th_hour_manifest(self):
        report = IMAGES.image_manifest(self.root)
        self.assertTrue(report["passed"])
        self.assertEqual(report["nativeWeatherImages"], 51)
        self.assertIn("weather-light-portrait-last-hour-fixture.png", report["names"])
        self.assertIn("weather-partial-forecast-fixture.png", report["names"])

    def test_missing_last_hour_capture_is_rejected(self):
        name = "weather-light-portrait-last-hour-fixture.png"
        (self.root / name).unlink()
        report = IMAGES.image_manifest(self.root)
        self.assertFalse(report["passed"])
        self.assertEqual(report["missing"], [name])

    def test_stale_extra_capture_is_rejected(self):
        name = "weather-large-type-small-phone-fixture.png"
        (self.root / name).write_bytes(PNG)
        report = IMAGES.image_manifest(self.root)
        self.assertFalse(report["passed"])
        self.assertEqual(report["unexpected"], [name])

    def test_empty_or_non_png_capture_is_rejected(self):
        name = "weather-partial-forecast-fixture.png"
        for contents in (b"", b"not a screenshot"):
            with self.subTest(contents=contents):
                (self.root / name).write_bytes(contents)
                report = IMAGES.image_manifest(self.root)
                self.assertFalse(report["passed"])
                self.assertEqual(report["invalid"], [name])


if __name__ == "__main__":
    unittest.main()
