import contextlib
import base64
import io
import json
from pathlib import Path
import struct
import sys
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
        self.write_fixtures("en")

    def write_fixtures(self, language):
        for name, (width, height) in images.expected_sizes(language).items():
            (self.root / name).write_bytes(png(width, height))

    def test_complete_production_component_manifest_includes_bottom_layouts(self):
        for language, main, compact in (("en", [312, 128], [274, 112]), ("ar", [340, 128], [298, 112])):
            with self.subTest(language=language):
                self.write_fixtures(language)
                report = images.image_manifest(self.root, language)
                self.assertTrue(report["passed"], report)
                self.assertEqual(report["language"], language)
                self.assertEqual(report["nativeCarPlayComponentImages"], 24)
                self.assertEqual(report["dimensions"]["speed-main-light-three-digits.png"], main)
                self.assertEqual(report["dimensions"]["speed-compact-dark-zero.png"], compact)
                self.assertEqual(report["dimensions"]["direct-trip-compact-dark-waiting.png"], [464, 112])
                self.assertEqual(report["dimensions"]["bottom-layout-compact-dark-information.png"], [720, 432])
                self.assertIn("not a connected CarPlay display", report["scope"])

    def test_other_language_dimensions_cannot_pass_the_requested_language(self):
        for actual, requested in (("en", "ar"), ("ar", "en")):
            with self.subTest(actual=actual, requested=requested):
                self.write_fixtures(actual)
                report = images.image_manifest(self.root, requested)
                self.assertFalse(report["passed"])
                self.assertEqual(report["language"], requested)
                self.assertEqual(set(report["invalid"]), {name for name in images.EXPECTED_IMAGES
                                                         if name.startswith("speed-")})
                self.assertEqual(report["missing"], [])
                self.assertEqual(report["unexpected"], [])

    def test_old_fixed_speed_dimensions_fail_in_both_languages(self):
        for language in ("en", "ar"):
            with self.subTest(language=language):
                self.write_fixtures(language)
                for name in images.EXPECTED_IMAGES:
                    if name.startswith("speed-"):
                        (self.root / name).write_bytes(png(264, 112) if "-compact-" in name else png(304, 128))
                report = images.image_manifest(self.root, language)
                self.assertFalse(report["passed"])
                self.assertEqual(len(report["invalid"]), 12)

    def test_near_miss_speed_widths_and_heights_are_rejected(self):
        name = "speed-main-light-three-digits.png"
        for language, width in (("en", 312), ("ar", 340)):
            self.write_fixtures(language)
            for dimensions in ((width - 1, 128), (width + 1, 128), (width, 127), (width, 129)):
                with self.subTest(language=language, dimensions=dimensions):
                    (self.root / name).write_bytes(png(*dimensions))
                    report = images.image_manifest(self.root, language)
                    self.assertFalse(report["passed"])
                    self.assertEqual(report["invalid"], [name])
                    self.assertIn("dimensions", report["errors"][name])

    def test_unsupported_language_is_rejected_before_simulator_or_output_changes(self):
        with self.assertRaisesRegex(ValueError, "Unsupported.*language"):
            images.image_manifest(self.root, "fr")
        target = self.root / "unsupported"
        with patch.object(images.subprocess, "check_output") as command, \
                self.assertRaisesRegex(ValueError, "Unsupported.*language"):
            images.collect("test-udid", target, "fr")
        command.assert_not_called()
        self.assertFalse(target.exists())

    def test_cli_requires_an_explicit_supported_language(self):
        arguments = ["collect_native_images.py", "test-udid", str(self.root / "collected")]
        for extra in ([], ["--language", "fr"]):
            with self.subTest(extra=extra), patch.object(sys, "argv", arguments + extra), \
                    patch.object(images, "collect") as collect, contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit) as result:
                    images.main()
                self.assertEqual(result.exception.code, 2)
                collect.assert_not_called()
        for language in ("en", "ar"):
            with self.subTest(language=language), patch.object(sys, "argv", arguments + ["--language", language]), \
                    patch.object(images, "collect") as collect:
                images.main()
                collect.assert_called_once_with("test-udid", self.root / "collected", language)

    def test_component_captures_without_the_new_bottom_layouts_are_rejected(self):
        for name in self.root.glob("bottom-layout-*.png"):
            name.unlink()
        report = images.image_manifest(self.root, "en")
        self.assertFalse(report["passed"])
        self.assertEqual(len(report["missing"]), 4)

    def test_missing_unavailable_arrival_capture_is_rejected(self):
        name = "direct-trip-main-dark-waiting.png"
        (self.root / name).unlink()
        report = images.image_manifest(self.root, "en")
        self.assertFalse(report["passed"])
        self.assertEqual(report["missing"], [name])

    def test_stale_extra_capture_is_rejected(self):
        name = "speed-old-vertical.png"
        (self.root / name).write_bytes(png(100, 100))
        report = images.image_manifest(self.root, "en")
        self.assertFalse(report["passed"])
        self.assertEqual(report["unexpected"], [name])

    def test_wrong_component_dimensions_are_rejected(self):
        name = "speed-main-light-three-digits.png"
        (self.root / name).write_bytes(png(128, 304))
        report = images.image_manifest(self.root, "en")
        self.assertFalse(report["passed"])
        self.assertEqual(report["invalid"], [name])
        self.assertIn("dimensions", report["errors"][name])

    def test_uniform_and_fully_transparent_images_are_rejected(self):
        name = "direct-trip-main-light-moving.png"
        for options in ({"blank": True}, {"transparent": True}):
            with self.subTest(options=options):
                (self.root / name).write_bytes(png(528, 112, **options))
                report = images.image_manifest(self.root, "en")
                self.assertFalse(report["passed"])
                self.assertEqual(report["invalid"], [name])
                self.assertIn("Blank", report["errors"][name])

    def test_corrupt_png_checksum_is_rejected(self):
        name = "speed-compact-light-zero.png"
        path = self.root / name
        corrupt = bytearray(path.read_bytes())
        corrupt[-1] ^= 1
        path.write_bytes(corrupt)
        report = images.image_manifest(self.root, "en")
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
            report = images.collect("test-udid", target, "en")
        self.assertTrue(report["passed"])
        self.assertEqual(report["language"], "en")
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
