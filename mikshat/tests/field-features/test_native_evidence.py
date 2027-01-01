"""Control-flow fixtures only; these files are never delivered as screenshots."""

import json
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import run_native as gate


class NativeEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.container = self.root / "container"
        source = self.container / "Documents/field-native-images"
        source.mkdir(parents=True)
        for number in range(32):
            name = "ar-parser-fixture-" + str(number) + "-light.png"
            (source / name).write_bytes(b"\x89PNG\r\n\x1a\n" + b"\0" * 8 + struct.pack(">II", 1170, 2532) + b"\0" * 5000)
            metadata = {"schema": "mikshat-field-uikit-capture-v2", "file": name, "language": "ar",
                        "interfaceStyle": "light",
                        "pointWidth": 390, "pointHeight": 844, "scale": 3,
                        "pixelWidth": 1170, "pixelHeight": 2532}
            (source / (name + ".json")).write_text(json.dumps(metadata))
        for suffix in ("entry", "open"):
            name = "ar-map-more-" + suffix + "-light.png"
            (source / name).write_bytes(b"\x89PNG\r\n\x1a\n" + b"\0" * 8 + struct.pack(">II", 1179, 2556) + b"\0" * 5000)
            metadata = {"schema": "mikshat-field-uikit-capture-v2", "file": name, "language": "ar",
                        "interfaceStyle": "light", "pointWidth": 393, "pointHeight": 852, "scale": 3,
                        "pixelWidth": 1179, "pixelHeight": 2556, "captureScope": "attached-map-scene",
                        "deviceFamily": "phone", "windowWidth": 393, "windowHeight": 852}
            (source / (name + ".json")).write_text(json.dumps(metadata))
        self.destination = self.root / "evidence"
        self.profile = self.destination / "phone-ar"
        self.profile.mkdir(parents=True)
        self.run = {"id": "phone-ar", "language": "ar", "family": "phone"}
        self.base = {"passed": True, "profile": "phone-ar", "language": "ar", "family": "phone"}
        def native_evaluation(*args, **kwargs):
            (self.profile / "summary.json").write_text(json.dumps(self.base))
            return dict(self.base)

        self.evaluator = patch.object(gate, "original_evaluate_mode", side_effect=native_evaluation)
        self.evaluator.start()
        self.addCleanup(self.evaluator.stop)

    def collect(self):
        def native_profile(*args):
            result = gate.native.evaluate_mode("automatic", self.profile, 0, False, True,
                                               language="ar", profile="phone-ar", family="phone")
            self.assertNotIn("fieldNativeImages", result)
            self.assertTrue(result["passed"])
            return result

        response = subprocess.CompletedProcess([], 0, stdout=str(self.container), stderr="")
        with patch.object(gate, "original_run_profile", side_effect=native_profile), \
                patch.object(gate.subprocess, "run", return_value=response):
            return gate.run_profile(self.run, "fixture-simulator", self.destination, None, None, None, True, [])

    def reevaluate(self):
        return gate.native.evaluate_mode("automatic", self.profile, 0, False, True,
                                         language="ar", profile="phone-ar", family="phone")

    def test_captured_result_matches_independent_aggregation(self):
        saved = self.collect()
        self.assertTrue(saved["passed"])
        self.assertEqual(len(saved["fieldNativeImages"]["images"]), 34)
        self.assertEqual(saved, self.reevaluate())
        self.assertEqual(saved, json.loads((self.profile / "summary.json").read_text()))

    def test_missing_capture_fails_even_after_a_saved_pass(self):
        saved = self.collect()
        next((self.profile / "field-images").glob("*.png")).unlink()
        checked = self.reevaluate()
        self.assertFalse(checked["passed"])
        self.assertNotEqual(saved, checked)
        self.assertEqual(len(checked["fieldNativeImages"]["images"]), 33)

    def test_modified_capture_metadata_fails_aggregation(self):
        saved = self.collect()
        path = next((self.profile / "field-images").glob("*.png.json"))
        metadata = json.loads(path.read_text())
        metadata["language"] = "en"
        path.write_text(json.dumps(metadata))
        checked = self.reevaluate()
        self.assertFalse(checked["passed"])
        self.assertNotEqual(saved, checked)

    def test_old_component_inventory_without_map_entry_proof_fails(self):
        self.collect()
        for path in (self.profile / "field-images").glob("ar-map-more-*.png"):
            path.unlink()
        self.assertFalse(self.reevaluate()["passed"])

    def test_unrelated_scene_image_cannot_replace_the_opened_more_menu(self):
        self.collect()
        path = self.profile / "field-images/ar-map-more-open-light.png"
        replacement = path.with_name("ar-another-scene-light.png")
        path.rename(replacement)
        metadata_path = path.with_name(path.name + ".json")
        metadata = json.loads(metadata_path.read_text())
        metadata["file"] = replacement.name
        replacement.with_name(replacement.name + ".json").write_text(json.dumps(metadata))
        metadata_path.unlink()
        result = self.reevaluate()
        self.assertEqual(len(result["fieldNativeImages"]["images"]), 34)
        self.assertFalse(result["passed"])
