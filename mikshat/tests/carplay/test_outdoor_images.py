import hashlib
import json
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import patch
import zlib

import run_native


def fixture_png(blank=False):
    def chunk(kind, payload):
        return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload))
    pixels = b"\x00\xff\xff\xff" + (b"\xff\xff\xff" if blank else b"\x00\x00\x00")
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 2, 1, 8, 2, 0, 0, 0)) +
            chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b""))


class OutdoorNativeImageTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.source = self.root / "Documents/MikshatOutdoorTestImages"
        self.source.mkdir(parents=True)
        self.target = self.root / "collected"
        for name in run_native.OUTDOOR_IMAGES:
            (self.source / name).write_bytes(fixture_png())
        self.write_manifest()

    def write_manifest(self):
        images = [{"name": p.name, "bytes": p.stat().st_size} for p in sorted(self.source.glob("*.png"))]
        (self.source / "manifest.json").write_text(json.dumps({"images": images}))

    def collect(self):
        with patch.object(run_native.native, "output", return_value=str(self.root)):
            return run_native.collect_outdoor_images("test-simulator", self.target)

    def test_complete_real_capture_manifest_is_decoded_and_collected(self):
        self.target.mkdir()
        (self.target / "stale.png").write_bytes(fixture_png())
        result = self.collect()
        self.assertTrue(result["passed"])
        self.assertEqual({p.name for p in self.target.glob("*.png")}, run_native.OUTDOOR_IMAGES)
        for record in result["images"]:
            self.assertEqual((record["width"], record["height"]), (2, 1))
            self.assertEqual(record["sha256"], hashlib.sha256(fixture_png()).hexdigest())

    def test_missing_or_stale_extra_capture_fails(self):
        name = next(iter(run_native.OUTDOOR_IMAGES))
        (self.source / name).unlink()
        with self.assertRaises(ValueError):
            self.collect()
        (self.source / name).write_bytes(fixture_png())
        (self.source / "outdoor-stale.png").write_bytes(fixture_png())
        with self.assertRaises(ValueError):
            self.collect()

    def test_duplicate_manifest_record_fails(self):
        path = self.source / "manifest.json"
        manifest = json.loads(path.read_text())
        manifest["images"].append(manifest["images"][0])
        path.write_text(json.dumps(manifest))
        with self.assertRaises(ValueError):
            self.collect()

    def test_unreported_or_truncated_image_payload_fails(self):
        name = next(iter(run_native.OUTDOOR_IMAGES))
        (self.source / name).write_bytes(fixture_png()[:33])
        with self.assertRaises(ValueError):
            self.collect()
        self.write_manifest()
        with self.assertRaises(ValueError):
            self.collect()

    def test_blank_image_cannot_pass_as_ui_evidence(self):
        name = next(iter(run_native.OUTDOOR_IMAGES))
        (self.source / name).write_bytes(fixture_png(blank=True))
        self.write_manifest()
        with self.assertRaisesRegex(ValueError, "blank"):
            self.collect()
