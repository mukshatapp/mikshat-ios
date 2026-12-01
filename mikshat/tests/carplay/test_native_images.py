import contextlib
import base64
import io
import json
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import patch
import zlib

import collect_native_images as images


def chunk(kind, payload):
    return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload) & 0xffffffff)


def png(width, height, *, blank=False, transparent=False, raw=None, compressed=None, depth=8, color=6):
    if raw is None:
        alpha = b"\0" if transparent else b"\xff"
        first = b"\xff\xff\xff" + alpha if blank else b"\0\0\0" + alpha
        row = first + (b"\xff\xff\xff" + alpha) * (width - 1)
        raw = (b"\0" + row) * height
    if compressed is None:
        compressed = zlib.compress(raw)
    header = struct.pack(">IIBBBBB", width, height, depth, color, 0, 0, 0)
    return images.PNG_SIGNATURE + chunk(b"IHDR", header) + chunk(b"IDAT", compressed) + chunk(b"IEND", b"")


class CarPlayNativeImageTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        for name, (width, height) in images.EXPECTED_SIZES.items():
            (self.root / name).write_bytes(png(width, height))

    def test_complete_production_component_manifest_includes_bottom_layouts(self):
        report = images.image_manifest(self.root)
        self.assertTrue(report["passed"], report)
        self.assertEqual(report["nativeCarPlayComponentImages"], 24)
        self.assertEqual(report["dimensions"]["speed-main-light-three-digits.png"], [304, 128])
        self.assertEqual(report["dimensions"]["direct-trip-compact-dark-waiting.png"], [464, 112])
        self.assertEqual(report["dimensions"]["bottom-layout-compact-dark-information.png"], [720, 432])
        self.assertIn("not a connected CarPlay display", report["scope"])

    def test_component_captures_without_the_new_bottom_layouts_are_rejected(self):
        for name in self.root.glob("bottom-layout-*.png"):
            name.unlink()
        report = images.image_manifest(self.root)
        self.assertFalse(report["passed"])
        self.assertEqual(len(report["missing"]), 4)

    def test_missing_unavailable_arrival_capture_is_rejected(self):
        name = "direct-trip-main-dark-waiting.png"
        (self.root / name).unlink()
        report = images.image_manifest(self.root)
        self.assertFalse(report["passed"])
        self.assertEqual(report["missing"], [name])

    def test_stale_extra_capture_is_rejected(self):
        name = "speed-old-vertical.png"
        (self.root / name).write_bytes(png(100, 100))
        report = images.image_manifest(self.root)
        self.assertFalse(report["passed"])
        self.assertEqual(report["unexpected"], [name])

    def test_wrong_component_dimensions_are_rejected(self):
        name = "speed-main-light-three-digits.png"
        (self.root / name).write_bytes(png(128, 304))
        report = images.image_manifest(self.root)
        self.assertFalse(report["passed"])
        self.assertEqual(report["invalid"], [name])
        self.assertIn("dimensions", report["errors"][name])

    def test_uniform_and_fully_transparent_images_are_rejected(self):
        name = "direct-trip-main-light-moving.png"
        for options in ({"blank": True}, {"transparent": True}):
            with self.subTest(options=options):
                (self.root / name).write_bytes(png(528, 112, **options))
                report = images.image_manifest(self.root)
                self.assertFalse(report["passed"])
                self.assertEqual(report["invalid"], [name])
                self.assertIn("Blank", report["errors"][name])

    def test_corrupt_png_checksum_is_rejected(self):
        name = "speed-compact-light-zero.png"
        path = self.root / name
        corrupt = bytearray(path.read_bytes())
        corrupt[-1] ^= 1
        path.write_bytes(corrupt)
        report = images.image_manifest(self.root)
        self.assertFalse(report["passed"])
        self.assertEqual(report["invalid"], [name])
        self.assertIn("checksum", report["errors"][name])

    def test_truncated_compressed_pixels_are_rejected_even_with_valid_chunk_checksums(self):
        path = self.root / "broken.png"
        raw = b"\0" + b"\0\0\0\xff\xff\xff\xff\xff"
        path.write_bytes(png(2, 1, compressed=zlib.compress(raw)[:-2]))
        with self.assertRaisesRegex(ValueError, "pixel stream"):
            images.inspect_png(path)

    def test_invalid_row_filter_is_rejected(self):
        path = self.root / "broken.png"
        path.write_bytes(png(2, 1, raw=b"\5" + b"\0\0\0\xff\xff\xff\xff\xff"))
        with self.assertRaisesRegex(ValueError, "row filter"):
            images.inspect_png(path)

    def test_all_png_row_filters_decode_nonblank_16bit_rgb(self):
        # Two RGB16 pixels: black then white. The second row is identical.
        row = b"\0" * 6 + b"\xff" * 6
        filtered_rows = {
            0: b"\0" + row + b"\0" + row,
            1: b"\1" + row + b"\1" + row,
            2: b"\2" + row + b"\2" + b"\0" * 12,
            3: b"\3" + row + b"\3" + b"\0" * 6 + b"\x80" * 6,
            4: b"\4" + row + b"\4" + b"\0" * 12,
        }
        for kind, raw in filtered_rows.items():
            with self.subTest(filter=kind):
                path = self.root / "decode.png"
                path.write_bytes(png(2, 2, raw=raw, depth=16, color=2))
                self.assertEqual(images.inspect_png(path), {"width": 2, "height": 2, "nonBlank": True})

    def test_collection_removes_old_output_and_emits_the_exact_manifest(self):
        source = self.root / "app-data/Documents/MikshatCarPlayTestImages"
        source.mkdir(parents=True)
        for name in images.EXPECTED_IMAGES:
            (self.root / name).replace(source / name)
        target = self.root / "collected"
        target.mkdir()
        (target / "old.png").write_bytes(b"stale")
        (target / "preview-old.png").write_bytes(b"stale")
        output = io.StringIO()
        with patch.object(images.subprocess, "check_output", return_value=str(self.root / "app-data")), \
                patch.object(images, "emit_previews") as previews, contextlib.redirect_stdout(output):
            report = images.collect("test-udid", target)
        self.assertTrue(report["passed"])
        self.assertEqual({path.name for path in target.glob("*.png")}, images.EXPECTED_IMAGES)
        self.assertEqual(json.loads((target / "manifest.json").read_text()), report)
        self.assertTrue(output.getvalue().startswith(images.MANIFEST_PREFIX))
        previews.assert_called_once_with(target)

    def test_previews_emit_only_the_two_requested_nonblank_components(self):
        def resize(command, **_):
            Path(command[-1]).write_bytes(Path(command[3]).read_bytes())
        output = io.StringIO()
        with patch.object(images.subprocess, "run", side_effect=resize), contextlib.redirect_stdout(output):
            images.emit_previews(self.root)
        reports = [json.loads(line.removeprefix(images.PREVIEW_PREFIX)) for line in output.getvalue().splitlines()]
        self.assertEqual([report["name"] for report in reports], ["preview-" + name for name in images.PREVIEW_NAMES])
        for report in reports:
            self.assertLessEqual(len(report["pngBase64"]), 200_000)
            self.assertTrue(base64.b64decode(report["pngBase64"]).startswith(images.PNG_SIGNATURE))
            self.assertIn("not a connected CarPlay display", report["scope"])

    def test_preview_limit_applies_to_the_encoded_payload(self):
        def resize(command, **_):
            Path(command[-1]).write_bytes(b"x" * 150_001)
        with patch.object(images.subprocess, "run", side_effect=resize), \
                self.assertRaisesRegex(ValueError, "byte limit"):
            images.emit_previews(self.root)


if __name__ == "__main__":
    unittest.main()
