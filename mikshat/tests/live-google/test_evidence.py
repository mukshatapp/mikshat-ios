import importlib.util
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import patch
import zlib


SPEC = importlib.util.spec_from_file_location("live_google_evidence", Path(__file__).with_name("evidence.py"))
evidence = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(evidence)


def chunk(kind, value):
    return struct.pack(">I", len(value)) + kind + value + struct.pack(">I", zlib.crc32(kind + value) & 0xFFFFFFFF)


def png(width=60, height=60, pixel=lambda x, y: (210, 205, 190), channels=3, filtering=0):
    rows, previous = bytearray(), bytearray(width * channels)
    for y in range(height):
        row = bytearray(channel for x in range(width) for channel in pixel(x, y))
        encoded = bytearray(row)
        if filtering in range(1, 5):
            for i, value in enumerate(row):
                left = row[i - channels] if i >= channels else 0
                up = previous[i]
                upper_left = previous[i - channels] if i >= channels else 0
                prediction = (left if filtering == 1 else up if filtering == 2 else
                              (left + up) // 2 if filtering == 3 else evidence._paeth(left, up, upper_left))
                encoded[i] = (value - prediction) & 255
        rows.extend(bytes([filtering]) + encoded)
        previous = row
    header = struct.pack(">IIBBBBB", width, height, 8, 2 if channels == 3 else 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


def textured(x, y):
    return ((x * 17 + y * 3) % 256, (x * 5 + y * 13) % 256, (x * 11 + y * 7) % 256)


class PixelEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.before, self.enabled, self.disabled = [self.root / (name + ".png") for name in ("before", "enabled", "disabled")]
        self.before.write_bytes(png())
        self.enabled.write_bytes(png(pixel=textured))
        self.disabled.write_bytes(png())

    def verify(self):
        return evidence.verify_triplet(self.before, self.enabled, self.disabled)

    def test_textured_change_and_reversal_are_required(self):
        result = self.verify()
        self.assertTrue(result["passed"], result)
        self.assertGreater(result["enabledVsBefore"]["changedFraction"], 0.20)
        self.assertEqual(result["disabledVsBefore"]["meanAbsoluteDelta"], 0)
        self.assertIn("not vendor", result["scope"])

    def test_blank_or_solid_enabled_map_fails_even_when_it_changes(self):
        for color in ((0, 0, 0), (255, 255, 255), (20, 70, 110)):
            with self.subTest(color=color):
                self.enabled.write_bytes(png(pixel=lambda x, y: color))
                self.assertFalse(self.verify()["passed"])

    def test_unchanged_and_nonrestoring_images_fail(self):
        self.enabled.write_bytes(self.before.read_bytes())
        self.assertFalse(self.verify()["passed"])
        self.enabled.write_bytes(png(pixel=textured))
        self.disabled.write_bytes(self.enabled.read_bytes())
        self.assertFalse(self.verify()["passed"])

    def test_small_per_pixel_tint_change_still_fails_restoration(self):
        self.disabled.write_bytes(png(pixel=lambda x, y: (228, 223, 208)))
        result = self.verify()
        self.assertEqual(result["disabledVsBefore"]["changedFraction"], 0)
        self.assertFalse(result["passed"])

    def test_ui_only_changes_outside_crop_do_not_pass(self):
        self.enabled.write_bytes(png(pixel=lambda x, y: (0, 0, 0) if y < 15 else (210, 205, 190)))
        self.assertFalse(self.verify()["passed"])

    def test_rgb_and_opaque_rgba_all_standard_filters_decode_equally(self):
        expected = evidence._decode(self.enabled)
        for filtering in range(5):
            with self.subTest(filtering=filtering):
                self.enabled.write_bytes(png(pixel=lambda x, y: (*textured(x, y), 255), channels=4, filtering=filtering))
                self.assertEqual(evidence._decode(self.enabled), expected)
                self.assertTrue(self.verify()["passed"])

    def test_transparency_and_mismatching_dimensions_fail(self):
        self.enabled.write_bytes(png(pixel=lambda x, y: (*textured(x, y), 0), channels=4))
        self.assertFalse(self.verify()["passed"])
        self.enabled.write_bytes(png(width=61, pixel=textured))
        self.assertFalse(self.verify()["passed"])

    def test_bad_crc_truncation_missing_file_and_invalid_filter_fail(self):
        valid = self.enabled.read_bytes()
        variants = (valid[:30], valid[:-12], valid + b"trailing", valid[:40] + bytes([valid[40] ^ 1]) + valid[41:],
                    png(pixel=textured, filtering=5), b"not a PNG",
                    valid[:33] + chunk(b"ABCD", b"") + valid[33:],
                    valid[:33] + chunk(b"aaad", b"") + valid[33:],
                    valid[:33] + chunk(b"PLTE", b"x") + valid[33:])
        for value in variants:
            with self.subTest(size=len(value)):
                self.enabled.write_bytes(value)
                self.assertFalse(self.verify()["passed"])
        self.enabled.unlink()
        result = self.verify()
        self.assertFalse(result["passed"])
        self.assertNotIn(str(self.enabled), str(result))

    def test_file_and_pixel_limits_are_enforced_before_decoding(self):
        with patch.object(evidence, "MAX_BYTES", 20):
            self.assertFalse(self.verify()["passed"])
        with patch.object(evidence, "MAX_PIXELS", 100):
            self.assertFalse(self.verify()["passed"])

    def test_inflate_overflow_truncation_and_trailing_streams_are_rejected(self):
        header = chunk(b"IHDR", struct.pack(">IIBBBBB", 60, 60, 8, 2, 0, 0, 0))
        for compressed in (zlib.compress(b"\x00" * 20000), zlib.compress(b"\x00" * 20),
                           zlib.compress(b"\x00" * (60 * 181)) + zlib.compress(b"extra")):
            self.enabled.write_bytes(b"\x89PNG\r\n\x1a\n" + header + chunk(b"IDAT", compressed) + chunk(b"IEND", b""))
            self.assertFalse(self.verify()["passed"])


if __name__ == "__main__":
    unittest.main()
