#!/usr/bin/env python3
"""Extend the existing app-hosted regression gate; never publish an application."""

import importlib.util
import json
from pathlib import Path
import shutil
import struct
import subprocess
import sys

from native_images import inspect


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
    "testExistingQiblaAndSeasonalSourceProduceRealUIKitImages",
    "testMoreMenuAndMapHUDProduceNativeImages",
    "testPublishedSpringSearchAndTilesProduceRealUIKitImages",
    "testPublishedOptionalRegionWorksWithNetworkDisabled",
    "testFieldTextContrastInLightAndDarkAppearances",
    "testVisibleMapMoreControlOpensSpringFromTheHomeScreen",
))
original_run_profile = native.run_profile
original_evaluate_mode = native.evaluate_mode
collecting_images = False


def image_manifest(directory, language, profile):
    records = []
    for path in sorted(directory.glob(language + "-*.png")):
        try:
            records.append(inspect(path, language))
        except (ValueError, OSError, KeyError):
            continue
    return {"profile": profile, "images": records,
            "scope": "Actual UIKit production views: 32 component captures plus two real app-window captures reached through the visible map More control. Live spring views use the public provider through the production transport; these are simulator captures, not physical-device or Metal overlay alignment proof.",
            "requiredImageCount": 34}


def add_image_evidence(result, directory, language, profile):
    manifest = image_manifest(directory / "field-images", language, profile)
    result["fieldNativeImages"] = manifest
    scene_images = [item for item in manifest["images"] if item.get("captureScope") == "attached-map-scene"]
    scene_names = {item["file"].removeprefix(language + "-").rsplit("-", 1)[0] for item in scene_images}
    result["passed"] = (result["passed"] and len(manifest["images"]) == 34
                        and len(scene_images) == 2 and scene_names == {"map-more-entry", "map-more-open"}
                        and all(item.get("deviceFamily") == profile.split("-", 1)[0] for item in scene_images))
    return result


def evaluate_mode(mode, directory, status, timed_out, production=False, language="ar", profile=None, family="phone"):
    result = original_evaluate_mode(mode, directory, status, timed_out, production,
                                    language=language, profile=profile, family=family)
    # The sequential runner first evaluates XCTest, then copies its captures.
    # Aggregation must independently re-evaluate those captures as well.
    if production and not collecting_images:
        result = add_image_evidence(result, directory, language, profile)
        (directory / "summary.json").write_text(json.dumps(result, indent=2) + "\n")
    return result


def run_profile(run, udid, destination, derived, plan, app, production, timings):
    global collecting_images
    collecting_images = True
    try:
        result = original_run_profile(run, udid, destination, derived, plan, app, production, timings)
    finally:
        collecting_images = False
    directory = destination / run["id"] / "field-images"
    directory.mkdir(parents=True, exist_ok=True)
    completed = subprocess.run(["xcrun", "simctl", "get_app_container", udid, native.BUNDLE, "data"],
                               capture_output=True, text=True, timeout=20)
    if completed.returncode == 0:
        source = Path(completed.stdout.strip()) / "Documents/field-native-images"
        if source.is_dir():
            for path in sorted(source.glob(run["language"] + "-*.png")):
                try:
                    inspect(path, run["language"])
                except (ValueError, OSError, KeyError):
                    continue
                shutil.copy2(path, directory / path.name)
                shutil.copy2(path.with_name(path.name + ".json"), directory / (path.name + ".json"))
    result = add_image_evidence(result, destination / run["id"], run["language"], run["id"])
    (directory / "manifest.json").write_text(json.dumps(result["fieldNativeImages"], indent=2) + "\n")
    (directory.parent / "summary.json").write_text(json.dumps(result, indent=2) + "\n")
    return result


native.run_profile = run_profile
native.evaluate_mode = evaluate_mode

if __name__ == "__main__":
    native.main()
