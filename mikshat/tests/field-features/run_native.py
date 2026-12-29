#!/usr/bin/env python3
"""Extend the existing app-hosted regression gate; never publish an application."""

import importlib.util
import json
from pathlib import Path
import shutil
import struct
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[3]
HARNESS = ROOT / "mikshat/tests/update-native"
sys.path.insert(0, str(HARNESS))
spec = importlib.util.spec_from_file_location("field_native_regression", HARNESS / "rotation_diagnostic.py")
native = importlib.util.module_from_spec(spec)
spec.loader.exec_module(native)
native.PRODUCTION_CASES = dict(native.PRODUCTION_CASES, MikshatFieldFeatureTests=(
    "testWindHUDPreservesZeroAndUnknownDirection",
    "testWeatherCacheCannotMasqueradeAsCurrentOrAnotherLocation",
    "testFloodClassificationDoesNotTreatBlueWaterAsFlood",
    "testExistingQiblaAndPendingSourceProduceRealUIKitImages",
    "testMoreMenuAndMapHUDProduceNativeImages",
    "testFieldTextContrastInLightAndDarkAppearances",
))
original_run_profile = native.run_profile


def run_profile(run, udid, destination, derived, plan, app, production, timings):
    result = original_run_profile(run, udid, destination, derived, plan, app, production, timings)
    directory = destination / run["id"] / "field-images"
    directory.mkdir(parents=True, exist_ok=True)
    completed = subprocess.run(["xcrun", "simctl", "get_app_container", udid, native.BUNDLE, "data"],
                               capture_output=True, text=True, timeout=20)
    records = []
    if completed.returncode == 0:
        source = Path(completed.stdout.strip()) / "Documents/field-native-images"
        if source.is_dir():
            for path in sorted(source.glob(run["language"] + "-*.png")):
                body = path.read_bytes()
                if body[:8] != b"\x89PNG\r\n\x1a\n" or len(body) < 5000:
                    continue
                width, height = struct.unpack(">II", body[16:24])
                if (width, height) not in ((390, 844), (844, 390)):
                    continue
                shutil.copy2(path, directory / path.name)
                records.append({"file": path.name, "width": width, "height": height, "bytes": len(body)})
    manifest = {"profile": run["id"], "images": records,
                "scope": "Actual UIKit production views in the native app-hosted test; component sizes, not physical rotation. Source-pending views contain no invented observations.",
                "requiredImageCount": 28}
    (directory / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    result["fieldNativeImages"] = manifest
    if len(records) != 28:
        result["passed"] = False
    return result


native.run_profile = run_profile

if __name__ == "__main__":
    native.main()
