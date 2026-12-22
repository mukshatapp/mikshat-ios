#!/usr/bin/env python3
"""Run CarPlay, weather and app regressions on an isolated iPhone simulator.

This checks UIKit, route state and location fixtures. It does not claim a real
CarPlay display connection, signed entitlement verification or vehicle testing.
"""

import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "mikshat/tests/update-native"))
import rotation_diagnostic as native
from simulator_boot import create_booted_simulator


CARPLAY_CLASSES = {
    "CarPlayServiceTests": 35,
    "CarPlaySceneDelegateTests": 2,
    "CarPlayManeuverMapperTests": 4,
    "CarPlayTripMetricsTests": 27,
    "MapTemplateBuilderTests": 24,
    "CarPlayRouterSharedSessionTests": 20,
    "CarPlaySharedGuidanceTests": 11,
    "CarPlayWidgetLayoutTests": 12,
    "CarPlaySpeedInfoViewTests": 13,
    "CarPlayActionTemplatesTests": 12,
    "NavigationDashboardLifecycleTests": 5,
}
NATIVE_CLASS_SOURCES = {
    "NavigationDashboardLifecycleTests": ROOT / "iphone/Maps/Tests/Core/Routing/NavigationDashboardLifecycleTests.swift",
}
APP_REGRESSION_CLASSES = {
    "SearchHistoryOnlyTests": ("UI/SearchOnMapTests/SearchHistoryOnlyTests.swift", 15),
    "SearchOnMapTests": ("UI/SearchOnMapTests/SearchOnMapTests.swift", 40),
    "MikshatResponsiveCompassTests": ("UI/SearchOnMapTests/MikshatResponsiveUITests.swift", 8),
    "MikshatResponsivePlaceCoordinatesTests": ("UI/SearchOnMapTests/MikshatResponsiveUITests.swift", 3),
    "MikshatResponsivePresentationTests": ("UI/SearchOnMapTests/MikshatResponsivePresentationTests.swift", 2),
    "MikshatPhoneCarPlayPresentationTests": ("UI/SearchOnMapTests/MikshatResponsivePresentationTests.swift", 2),
    "MikshatMemoryDiagnosticsTests": ("UI/SearchOnMapTests/MikshatMemoryDiagnosticsTests.swift", 2),
    "MikshatHeadingCacheLifecycleTests": ("UI/SearchOnMapTests/MikshatMemoryDiagnosticsTests.swift", 2),
    "MikshatWeatherViewTests": ("UI/Weather/MikshatWeatherViewTests.swift", 7),
    "BookmarksListSortingTests": ("Bookmarks/BookmarksListSortingTests.swift", 12),
    "RecentlyDeletedCategoriesViewModelTests": (
        "Bookmarks/Categories/RecentlyDeletedTests/RecentlyDeletedCategoriesViewModelTests.swift", 19),
    "TrackRecordingManagerTests": ("Core/TrackRecorder/TrackRecordingManagerTests.swift", 9),
    "MikshatSubscriptionEntitlementTests": ("UI/Subscriptions/MikshatSubscriptionEntitlementTests.swift", 11),
    "DeepLinkHandlerTests": ("Core/DeepLink/DeepLinkHandlerTests.swift", 12),
    "GeoNavigationToOMURLConverterTests": (
        "Core/GeoNavigationToOMURLConverterTests/GeoNavigationToOMURLConverterTests.swift", 11),
    "MikshatSupplementaryMapsTests": ("Core/Storage/MikshatSupplementaryMapsTests.swift", 4),
    "MikshatMeasurementTests": ("UI/SearchOnMapTests/MikshatMeasurementTests.swift", 5),
    "MikshatObservationsTests": ("Core/MikshatObservationsTests.swift", 14),
    "MikshatOfflineWeatherTests": ("UI/Weather/MikshatOfflineWeatherTests.swift", 3),
    "MikshatPrayerTimesViewTests": ("UI/PrayerTimes/MikshatPrayerTimesViewTests.swift", 6),
    "MikshatRainImageryTests": ("UI/SearchOnMapTests/MikshatRainImageryTests.swift", 10),
    "MikshatTypographyTests": ("UI/MikshatTypographyTests.swift", 6),
    "MikshatOutdoorIntegrationTests": ("UI/MikshatOutdoorIntegrationTests.swift", 8),
}
OUTDOOR_IMAGES = frozenset({
    "outdoor-settings.png", "outdoor-region-selection.png",
    "outdoor-observation-cards-fixture.png", "outdoor-offline-observations-fixture.png",
    "outdoor-offline-weather-confirm-fixture.png", "outdoor-rain-unavailable.png",
})
RESPONSIVE_CLASS = "MikshatResponsiveNavigationTests"
INTERRUPTED_CASE_EVENT = re.compile(
    r"^(?P<event>Test Case[ \t]+(?P<quote>['\"])-\[[^\r\n'\"]+\](?P=quote))"
    r"(?P<message>\d{4}-\d{2}-\d{2}[ \t]+\d{2}:\d{2}:\d{2}\.\d+[+-]\d{4}"
    r"[^\r\n]*\[\d+:[0-9a-fA-F]+\][^\r\n]*)\r?\n"
    r"[ \t]+(?P<outcome>(?:started|passed|failed|skipped|cancelled|canceled)\b[^\r\n]*)",
    re.MULTILINE | re.IGNORECASE,
)


def required_cases():
    cases = {}
    directory = ROOT / "iphone/Maps/Tests/Classes/CarPlay"
    for name, minimum in CARPLAY_CLASSES.items():
        source = NATIVE_CLASS_SOURCES.get(name, directory / (name + ".swift")).read_text()
        if not re.search(r"\bclass\s+" + name + r"\s*:\s*XCTestCase\b", source):
            raise ValueError("Missing XCTest class: " + name)
        methods = re.findall(r"^\s+func\s+(test\w+)\s*\(", source, re.MULTILINE)
        if len(methods) < minimum or len(methods) != len(set(methods)):
            raise ValueError("Incomplete or repeated source cases in " + name)
        cases[name] = methods
    source = (ROOT / "iphone/Maps/Tests/UI/SearchOnMapTests/MikshatResponsiveUITests.swift").read_text()
    match = re.search(r"^final class " + RESPONSIVE_CLASS + r": XCTestCase \{(.*?)^\}",
                      source, re.MULTILINE | re.DOTALL)
    if not match:
        raise ValueError("Missing phone navigation regression class")
    methods = re.findall(r"^\s+func\s+(test\w+)\s*\(", match[1], re.MULTILINE)
    if len(methods) != 4 or len(methods) != len(set(methods)):
        raise ValueError("Expected all four phone navigation regression cases")
    cases[RESPONSIVE_CLASS] = methods
    # The two active-Metal road-entry cases need the large map fixtures and have
    # their own gate; keep the four ordinary phone entry regressions here.
    cases["MikshatRoutingEntryTests"] = list(native.PRODUCTION_CASES["MikshatRoutingEntryTests"])
    for name, (relative_source, minimum) in APP_REGRESSION_CLASSES.items():
        source = (ROOT / "iphone/Maps/Tests" / relative_source).read_text()
        match = re.search(r"^(?:final\s+)?class\s+" + re.escape(name) + r"\s*:\s*XCTestCase\s*\{(.*?)^\}",
                          source, re.MULTILINE | re.DOTALL)
        if not match:
            raise ValueError("Missing app regression class: " + name)
        methods = re.findall(r"^\s+func\s+(test\w+)\s*\(", match[1], re.MULTILINE)
        if len(methods) < minimum or len(methods) != len(set(methods)):
            raise ValueError("Incomplete or repeated source cases in " + name)
        cases[name] = methods
    return cases


def native_target(plan):
    found = []
    def visit(value):
        if isinstance(value, dict):
            if value.get("BlueprintName") == "OMapsTests" or str(value.get("TestBundlePath", "")).endswith("/OMapsTests.xctest"):
                found.append(value)
            for child in value.values():
                visit(child)
        elif isinstance(value, list):
            for child in value:
                visit(child)
    visit(plan)
    if len(found) != 1:
        raise ValueError("Expected exactly one native OMapsTests target")
    return found[0]


def localized_plan(plan, language, region):
    result = native.patch_plan(plan, "automatic", production=True, language=language, region=region)
    target = native_target(result)
    arguments = [argument for argument in target["CommandLineArguments"] if argument != native.PRODUCTION_FLAG]
    arguments += ["-MikshatCarPlayTestLanguage", language]
    target["CommandLineArguments"] = arguments
    return result


def analyze(log, cases):
    spec = importlib.util.spec_from_file_location("carplay_native_results", ROOT / "mikshat/tests/weather-data/verify-native-results.py")
    verifier = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(verifier)
    verifier.EXPECTED_CLASSES = {name: len(methods) for name, methods in cases.items()}
    text = log.read_text(errors="replace") if log.exists() else ""
    # XCTest and NSLog can write between the quoted case identity and outcome.
    # Keep the entire NSLog message so errors still block a successful result.
    text, normalized_events = INTERRUPTED_CASE_EVENT.subn(
        lambda match: match["message"] + "\n" + match["event"] + " " + match["outcome"], text)
    result = verifier.analyze(text)
    result["interruptedCaseEventsNormalized"] = normalized_events
    expected = {(name, method) for name, methods in cases.items() for method in methods}
    observed = {identity for event in verifier.CASE_EVENT.finditer(text)
                if (identity := verifier.case_identity(event[2])) is not None}
    result["missingCases"] = sorted(f"{name}.{method}" for name, method in expected - observed)
    result["unexpectedCases"] = sorted(f"{name}.{method}" for name, method in observed - expected)
    result["passed"] = result["passed"] and observed == expected
    return result


def prepare_host(udid, derived, directory):
    report = {"bundleIdentifier": native.BUNDLE, "installed": False,
              "locationGrantCommandSucceeded": False}
    try:
        _, _, app = native.compiled_outputs(derived, production=True)
        native.install_app(udid, app, directory)
        report["installed"] = True
        # A fresh simulator otherwise leaves the location prompt over the host.
        # These app regressions require a foreground window, not permission UI.
        native.command(["xcrun", "simctl", "privacy", udid, "grant", "location", native.BUNDLE],
                       capture_output=True, timeout=30)
        report["locationGrantCommandSucceeded"] = True
        return report
    finally:
        (directory / "host-preparation.json").write_text(json.dumps(report, indent=2) + "\n")


def collect_settings_images(udid, directory):
    container = Path(native.output(["xcrun", "simctl", "get_app_container", udid,
                                    "com.mikshat.maps.debug", "data"]).strip())
    source = container / "Documents/MikshatSettingsTestImages"
    images = sorted(path for path in source.glob("settings-*.png")
                    if re.fullmatch(r"settings-[a-z0-9-]+\.png", path.name) and path.is_file())
    if not images:
        raise RuntimeError("The native settings and app information screenshots are missing")
    directory.mkdir(parents=True, exist_ok=True)
    for previous in directory.glob("*.png"):
        previous.unlink()
    records = []
    for path in images:
        payload = path.read_bytes()
        if not payload.startswith(b"\x89PNG\r\n\x1a\n"):
            raise RuntimeError("Invalid native settings screenshot: " + path.name)
        shutil.copy2(path, directory / path.name)
        records.append({"name": path.name, "bytes": len(payload),
                        "sha256": hashlib.sha256(payload).hexdigest()})
    (directory / "manifest.json").write_text(json.dumps({"images": records}, indent=2) + "\n")
    return records


def collect_outdoor_images(udid, directory):
    from collect_native_images import inspect_png

    container = Path(native.output(["xcrun", "simctl", "get_app_container", udid,
                                    "com.mikshat.maps.debug", "data"]).strip())
    source = container / "Documents/MikshatOutdoorTestImages"
    manifest = json.loads((source / "manifest.json").read_text())
    images = manifest.get("images", [])
    names = [item.get("name") for item in images]
    actual = {path.name for path in source.glob("*.png") if path.is_file()}
    if len(names) != len(set(names)) or set(names) != OUTDOOR_IMAGES or actual != OUTDOOR_IMAGES:
        raise ValueError("Expected the exact six actual outdoor UIKit captures")
    records = []
    for item in sorted(images, key=lambda record: record["name"]):
        path = source / item["name"]
        payload = path.read_bytes()
        if len(payload) != item.get("bytes"):
            raise ValueError("Outdoor UIKit capture size does not match its manifest: " + path.name)
        decoded = inspect_png(path)
        if not decoded["nonBlank"]:
            raise ValueError("Outdoor UIKit capture is blank: " + path.name)
        records.append({"name": path.name, "bytes": len(payload), "sha256": hashlib.sha256(payload).hexdigest(),
                        "width": decoded["width"], "height": decoded["height"]})
    directory.mkdir(parents=True, exist_ok=True)
    for previous in directory.glob("*.png"):
        previous.unlink()
    for record in records:
        shutil.copy2(source / record["name"], directory / record["name"])
    report = {"passed": True, "images": records,
              "scope": "Actual app-hosted UIKit with explicit data fixtures; no active Metal or physical-device assertion"}
    (directory / "manifest.json").write_text(json.dumps(report, indent=2) + "\n")
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--language", choices=("ar", "en"), required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--derived-data", type=Path, default=ROOT / "build/SearchDerivedData")
    options = parser.parse_args()
    directory = options.output_dir.resolve()
    directory.mkdir(parents=True, exist_ok=True)
    region = "SA" if options.language == "ar" else "US"
    udid = None
    summary = {"passed": False, "language": options.language, "region": region,
               "sourceHead": os.environ.get("CM_COMMIT") or os.environ.get("GITHUB_SHA"),
               "scope": "App-hosted CarPlay, weather and app regressions on an isolated iPhone simulator; no physical CarPlay, live StoreKit transaction or entitlement assertion"}
    try:
        cases = required_cases()
        (directory / "required-cases.json").write_text(json.dumps(cases, indent=2) + "\n")
        toolchain = native.output(["xcodebuild", "-version"])
        (directory / "toolchain.txt").write_text(toolchain + "\n")
        if "Xcode 27.0" not in toolchain:
            raise RuntimeError("The CarPlay gate requires Xcode 27.0")
        runtimes = json.loads(native.output(["xcrun", "simctl", "list", "--json", "runtimes"]))["runtimes"]
        matching = [runtime for runtime in runtimes if runtime.get("isAvailable")
                    and runtime.get("version") == "27.0" and "iOS" in runtime.get("identifier", "")]
        if len(matching) != 1:
            raise RuntimeError("Exactly one available iOS 27.0 runtime is required")
        udid = create_booted_simulator("Mikshat CarPlay " + options.language,
                                       "com.apple.CoreSimulator.SimDeviceType.iPhone-16", matching[0]["identifier"],
                                       directory / "simulator-boot")
        (directory / "simulator.json").write_text(json.dumps({"udid": udid, "runtime": matching[0]}, indent=2) + "\n")
        common = ["-workspace", "xcode/omim.xcworkspace", "-scheme", "OMaps", "-configuration", "Debug",
                  "-sdk", "iphonesimulator", "-destination", "id=" + udid,
                  "-destination-timeout", "120", "-derivedDataPath", str(options.derived_data),
                  "-testLanguage", options.language, "-testRegion", region,
                  "ARCHS=" + os.uname().machine, "ONLY_ACTIVE_ARCH=YES",
                  "CODE_SIGNING_REQUIRED=NO", "CODE_SIGNING_ALLOWED=NO"]
        with (directory / "xcodebuild-build.log").open("w") as log:
            native.command(["xcodebuild", "build-for-testing", *common,
                            "-resultBundlePath", str(directory / "Build.xcresult")],
                           stdout=log, stderr=subprocess.STDOUT, timeout=3300)
        products = options.derived_data / "Build/Products"
        plans = []
        for path in products.glob("*.xctestrun"):
            if path.name.startswith(("MikshatTitleInsets-", "MikshatRenderer", "MikshatCarPlay-")):
                continue
            plan = plistlib.loads(path.read_bytes())
            try:
                native_target(plan)
            except ValueError:
                continue
            plans.append(plan)
        if len(plans) != 1:
            raise RuntimeError("Expected exactly one original compiled OMapsTests plan")
        summary["hostPreparation"] = prepare_host(udid, options.derived_data, directory)
        plan = localized_plan(plans[0], options.language, region)
        plan_path = products / ("MikshatCarPlay-" + options.language + ".xctestrun")
        plan_path.write_bytes(plistlib.dumps(plan))
        (directory / "test-launch.json").write_text(json.dumps({
            "language": options.language, "region": region,
            "arguments": native_target(plan)["CommandLineArguments"]}, indent=2) + "\n")
        filters = [f"-only-testing:OMapsTests/{name}/{method}"
                   for name, methods in cases.items() for method in methods]
        command = ["xcodebuild", "test-without-building", "-xctestrun", str(plan_path),
                   "-destination", "id=" + udid, "-destination-timeout", "120",
                   "-resultBundlePath", str(directory / "Tests.xcresult"),
                   # System diagnostics can stall after the test host has exited successfully.
                   "-collect-test-diagnostics", "never",
                   "-parallel-testing-enabled", "NO", "-maximum-concurrent-test-simulator-destinations", "1",
                   "-test-timeouts-enabled", "YES", "-default-test-execution-time-allowance", "120",
                   "-maximum-test-execution-time-allowance", "180", *filters,
                   "CODE_SIGNING_REQUIRED=NO", "CODE_SIGNING_ALLOWED=NO"]
        log_path = directory / "xcodebuild-test.log"
        with log_path.open("w") as log:
            result = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, text=True, timeout=1200)
        summary["commandExitStatus"] = result.returncode
        summary["nativeExecution"] = analyze(log_path, cases)
        summary["passed"] = result.returncode == 0 and summary["nativeExecution"]["passed"]
        summary["classification"] = "nativeTestsPassed" if summary["passed"] else "nativeTestsFailed"
        if summary["passed"]:
            # The simulator is removed below. Collect real UIKit fixture images
            # now, checking the exact weather manifest rather than stale counts.
            collector = ROOT / "mikshat/tests/weather-data/collect-native-images.py"
            with (directory / "native-images.log").open("w") as images_log:
                native.command([sys.executable, str(collector), udid, str(directory / "images")],
                               stdout=images_log, stderr=subprocess.STDOUT, timeout=120)
            summary["nativeWeatherImagesVerified"] = True
            image_lines = (directory / "native-images.log").read_text().splitlines()
            manifests = [json.loads(line) for line in image_lines if line.startswith('{"nativeWeatherImages":')]
            if len(manifests) != 1 or not manifests[0].get("passed"):
                raise RuntimeError("Missing exact native weather image manifest")
            summary["nativeWeatherImages"] = manifests[0]
            # Keep the two bounded real-UIKit previews accessible through job
            # logs as well as artifacts; no temporary download URL is required.
            for line in image_lines:
                if line.startswith("MIKSHAT_WEATHER_PREVIEW ") and len(line) <= 200_000:
                    print(line, flush=True)
            collector = ROOT / "mikshat/tests/carplay/collect_native_images.py"
            with (directory / "carplay-native-images.log").open("w") as images_log:
                native.command([sys.executable, str(collector), udid, str(directory / "images/carplay"),
                                "--language", options.language],
                               stdout=images_log, stderr=subprocess.STDOUT, timeout=120)
            image_lines = (directory / "carplay-native-images.log").read_text().splitlines()
            prefix = "MIKSHAT_CARPLAY_IMAGE_MANIFEST "
            manifests = [json.loads(line[len(prefix):]) for line in image_lines if line.startswith(prefix)]
            if (len(manifests) != 1 or not manifests[0].get("passed")
                    or manifests[0].get("language") != options.language):
                raise RuntimeError("Missing exact native CarPlay component image manifest")
            summary["nativeCarPlayImages"] = manifests[0]
            summary["nativeCarPlayImagesVerified"] = True
            for line in image_lines:
                if line.startswith("MIKSHAT_CARPLAY_PREVIEW ") and len(line) <= 200_000:
                    print(line, flush=True)
            summary["nativeSettingsImages"] = collect_settings_images(udid, directory / "settings-images")
            summary["nativeOutdoorImages"] = collect_outdoor_images(udid, directory / "outdoor-images")
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        summary["passed"] = False
        summary["error"] = str(error)
        if summary.get("nativeExecution", {}).get("passed"):
            summary["classification"] = "nativeEvidenceFailed"
        else:
            summary["classification"] = "buildFailed" if getattr(error, "cmd", [])[:2] == ["xcodebuild", "build-for-testing"] else "infrastructureFailed"
        if summary["classification"] == "buildFailed":
            log = directory / "xcodebuild-build.log"
            if log.exists():
                lines = log.read_text(errors="replace").splitlines()
                diagnostics = [line for line in lines if ": error:" in line or "fatal error:" in line]
                for line in diagnostics[:40] or lines[-40:]:
                    print(line, flush=True)
    finally:
        if udid is not None:
            for operation in ("shutdown", "delete"):
                try:
                    subprocess.run(["xcrun", "simctl", operation, udid], text=True, capture_output=True, timeout=30)
                except (OSError, subprocess.TimeoutExpired) as error:
                    summary.setdefault("cleanupErrors", []).append(str(error))
        (directory / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
        print(json.dumps(summary), flush=True)
    if not summary["passed"]:
        raise SystemExit("CarPlay native verification did not establish all required tests passing")


if __name__ == "__main__":
    main()
