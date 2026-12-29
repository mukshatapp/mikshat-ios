import json
from pathlib import Path
import struct
import tempfile
import unittest

from native_images import inspect


class NativeImageMetadataTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path = Path(self.temp.name) / "ar-view-light.png"

    def fixture(self, scale=3, width=390, height=844):
        # Metadata-parser fixture only; never delivered as an image or app screenshot.
        self.path.write_bytes(b"\x89PNG\r\n\x1a\n" + b"\0" * 8 + struct.pack(">II", width * scale, height * scale) + b"\0" * 5000)
        self.meta = {"schema": "mikshat-field-uikit-capture-v2", "file": self.path.name, "language": "ar",
                     "interfaceStyle": "light",
                     "pointWidth": width, "pointHeight": height, "scale": scale,
                     "pixelWidth": width * scale, "pixelHeight": height * scale}
        self.write_metadata()

    def write_metadata(self):
        self.path.with_name(self.path.name + ".json").write_text(json.dumps(self.meta))

    def test_actual_retina_pixel_scales(self):
        for scale in (1, 2, 3):
            self.fixture(scale)
            self.assertEqual(inspect(self.path, "ar")["pixelWidth"], 390 * scale)

    def test_landscape_native_image(self):
        self.fixture(2, 844, 390)
        self.assertEqual(inspect(self.path, "ar")["pixelHeight"], 780)

    def test_mismatched_point_or_pixel_metadata_fails(self):
        self.fixture()
        self.meta["pixelWidth"] = 390
        self.write_metadata()
        with self.assertRaises(ValueError):
            inspect(self.path, "ar")

    def test_wrong_language_fails(self):
        self.fixture()
        with self.assertRaises(ValueError):
            inspect(self.path, "en")

    def test_actual_appearance_must_match_capture_name(self):
        self.fixture()
        self.meta["interfaceStyle"] = "dark"
        self.write_metadata()
        with self.assertRaises(ValueError):
            inspect(self.path, "ar")

    def test_missing_metadata_fails(self):
        self.fixture()
        self.path.with_name(self.path.name + ".json").unlink()
        with self.assertRaises(FileNotFoundError):
            inspect(self.path, "ar")
