#!/usr/bin/env python3
"""Run the actual weather UIKit tests without compiling the map application.

The isolated UIKit application hosts production weather/data code, all real
weather view tests and the exact responsive viewport helper. Its only app bridge
is localization through the actual strings resource and exact shared colors.
"""

import argparse
from collections import Counter, defaultdict
from contextlib import contextmanager
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(ROOT / "mikshat/tests/carplay"))
import run_native
from simulator_boot import create_booted_simulator
from probe_process import ProbeDeadlineError, ProbeStages

MODULE = "MikshatWeatherUIProbe"
HOST_BUNDLE_ID = "com.mikshat.weather-ui-probe"
TEST_CLASS = "MikshatWeatherViewTests"
CONTROLLER = ROOT / "iphone/Maps/UI/Mikshat/Weather/MikshatWeatherViewController.swift"
DATA = CONTROLLER.with_name("MikshatWeatherData.swift")
FORECAST = CONTROLLER.with_name("MikshatWeatherForecast.swift")
OFFLINE = CONTROLLER.with_name("MikshatOfflineWeather.swift")
FONT = ROOT / "iphone/Maps/Extensions/Fonts/MikshatFont.swift"
FONT_FILES = tuple(ROOT / "data/fonts" / (name + ".ttf") for name in (
    "Zain-ExtraLight", "Zain-Light", "Zain-Regular", "00_NotoNaskhArabic-Regular", "Zain-ExtraBold", "Zain-Black"))
TEST_SOURCE = ROOT / "iphone/Maps/Tests/UI/Weather/MikshatWeatherViewTests.swift"
VIEWPORT_SOURCE = ROOT / "iphone/Maps/Tests/UI/SearchOnMapTests/MikshatResponsiveUITests.swift"
STYLE_SOURCE = ROOT / "iphone/Maps/UI/Mikshat/MikshatInterface.swift"
BASELINE_CASE = "testFixtureForecastSupportsRTLAppearanceAndNativeScreenshots"
BASELINE_MESSAGE = "Clipped multiline weather.current [Current conditions]: compact-phone-portrait"
CONTEXT_MARKER = "MIKSHAT_WEATHER_UI_PROBE_CONTEXT"
PREFLIGHT_BUDGET_SECONDS = 780
STARTUP_BUDGET_SECONDS = 360
# Two full boot attempts, first-failure diagnostics and both owned-device
# cleanups total 355s. Final-failure diagnostics share the remaining deadline.
STARTUP_LIMITS = {"boot_timeout": 120, "command_timeout": 15,
                  "diagnostic_timeout": 5, "cleanup_timeout": 10}
XCODEBUILD_BUDGET_SECONDS = 480
CLEANUP_COMMAND_SECONDS = 15


@contextmanager
def temporary_project_directory(summary):
    directory = tempfile.TemporaryDirectory(prefix="mikshat-weather-ui-")
    body_failed = False
    try:
        yield directory.name
    except BaseException:
        body_failed = True
        raise
    finally:
        try:
            directory.cleanup()
        except OSError as error:
            summary.setdefault("cleanupErrors", []).append(str(error))
            # Keep a timeout or interruption as the primary failure, while a
            # cleanup failure alone must still prevent a successful preflight.
            if not body_failed:
                raise


def output(arguments, *, cwd=None, timeout=60):
    return subprocess.run(arguments, cwd=cwd, text=True, capture_output=True,
                          timeout=timeout, check=True).stdout.strip()


def load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def extract_enum(source, name):
    """Copy a complete enum body verbatim, including nested function braces."""
    start = source.index("enum " + name + " {")
    previous_line = source.rfind("\n", 0, start - 1) + 1
    if source[previous_line:start].strip() == "@MainActor":
        start = previous_line
    opening = source.index("{", start)
    depth = 1
    for position in range(opening + 1, len(source)):
        if source[position] == "{":
            depth += 1
        elif source[position] == "}":
            depth -= 1
            if depth == 0:
                return source[start:position + 1] + "\n"
    raise ValueError("Unclosed production enum " + name)


def source_bytes(path, ref=None, stages=None):
    if ref is None:
        return path.read_bytes()
    arguments = ["git", "show", ref + ":" + str(path.relative_to(ROOT))]
    if stages is not None:
        stages.run("controller-revision", arguments, 30, cwd=ROOT, capture=True)
        return (stages.directory / "controller-revision.log").read_bytes()
    return subprocess.run(arguments, cwd=ROOT, capture_output=True, check=True, timeout=30).stdout


def prepare_project(directory, language, controller_ref=None, stages=None):
    source = TEST_SOURCE.read_text()
    marker = "@testable import Organic_Maps__Debug_\n"
    if source.count(marker) != 1:
        raise ValueError("Expected exactly one app-module import in the real weather tests")
    cases = re.findall(r"^\s+func\s+(test\w+)\s*\(", source, re.MULTILINE)
    if len(cases) != 7 or len(set(cases)) != 7:
        raise ValueError("Expected exactly the seven real weather UIKit test methods")
    production = directory / "Sources" / MODULE
    tests = directory / "Tests" / (MODULE + "Tests")
    production.mkdir(parents=True)
    tests.mkdir(parents=True)
    manifest = {}

    def record(path, data, **details):
        manifest[str(path.relative_to(ROOT))] = {
            "sha256": hashlib.sha256(data).hexdigest(), **details,
        }

    for path in (CONTROLLER, DATA, FORECAST, OFFLINE, FONT):
        data = source_bytes(path, controller_ref if path == CONTROLLER else None, stages)
        (production / path.name).write_bytes(data)
        record(path, data, revision=(controller_ref or "working-tree") if path == CONTROLLER else "working-tree")
    fonts = production / "Resources" / "fonts"
    fonts.mkdir(parents=True)
    for path in FONT_FILES:
        shutil.copy2(path, fonts / path.name)
        record(path, path.read_bytes())
    record(TEST_SOURCE, TEST_SOURCE.read_bytes())
    (tests / TEST_SOURCE.name).write_text(source.replace(marker, f"@testable import {MODULE}\n"))

    viewport_data = VIEWPORT_SOURCE.read_bytes()
    viewport = extract_enum(viewport_data.decode(), "ResponsiveFixtureViewport")
    (tests / "ResponsiveFixtureViewport.swift").write_text("import UIKit\nimport XCTest\n\n" + viewport)
    record(VIEWPORT_SOURCE, viewport_data, extractedEnumSHA256=hashlib.sha256(viewport.encode()).hexdigest())

    style_data = STYLE_SOURCE.read_bytes()
    style = extract_enum(style_data.decode(), "MikshatStyle")
    colors = style[:style.index("  static func label(")] + "}\n"
    if not all("static let " + name + " = UIColor(" in colors
               for name in ("green", "cream", "gold", "cyan", "night")):
        raise ValueError("The exact production palette could not be isolated")
    record(STYLE_SOURCE, style_data, extractedColorsSHA256=hashlib.sha256(colors.encode()).hexdigest())
    bridges = f'''import UIKit

// These palette declarations are extracted verbatim from MikshatInterface.swift.
{colors}
private let weatherProbeStrings: Bundle = {{
  let requested = "{language}"
  precondition(Bundle.main.bundleIdentifier == "{HOST_BUNDLE_ID}",
               "Weather UIKit actions require the real UIApplication test host")
  precondition(Bundle.main.preferredLocalizations.first?.hasPrefix(requested) == true,
               "The native weather probe must run in its requested UI language")
  guard let path = Bundle.main.path(forResource: requested, ofType: "lproj"),
        let bundle = Bundle(path: path) else {{
    preconditionFailure("Missing actual weather localization resource")
  }}
  NSLog("MIKSHAT_WEATHER_UI_PROBE_LANGUAGE %@ %@", requested,
        Bundle.main.preferredLocalizations.joined(separator: ","))
  guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {{
    preconditionFailure("The actual weather test process has no Documents directory")
  }}
  let context = ["documents": documents.path, "bundleIdentifier": Bundle.main.bundleIdentifier ?? ""]
  let contextData = try! JSONSerialization.data(withJSONObject: context, options: [.sortedKeys])
  NSLog("{CONTEXT_MARKER} %@", String(data: contextData, encoding: .utf8)!)
  return bundle
}}()
func L(_ key: String) -> String {{
  weatherProbeStrings.localizedString(forKey: key, value: nil, table: "Localizable")
}}
'''
    (production / "ApplicationBridges.swift").write_text(bridges)
    for locale in ("en", "ar"):
        strings = ROOT / f"iphone/Maps/LocalizedStrings/{locale}.lproj/Localizable.strings"
        target = production / "Resources" / (locale + ".lproj")
        target.mkdir(parents=True)
        shutil.copy2(strings, target / strings.name)
        record(strings, strings.read_bytes())
    builder_path = Path(__file__).with_name("probe_ui_host.py")
    builder = load_module("weather_ui_host_builder", builder_path)
    host = builder.prepare_host_project(directory, language)
    if host["scheme"] != MODULE or host["appBundleIdentifier"] != HOST_BUNDLE_ID:
        raise ValueError("The real UIKit host must use the expected module and bundle identifier")
    record(builder_path, builder_path.read_bytes())
    return cases, manifest, host


def baseline_failure_is_exact(log_path, cases, result):
    """A diagnostic baseline passes only by reproducing the specific real bug."""
    verifier = load_module("weather_ui_baseline_results", ROOT / "mikshat/tests/weather-data/verify-native-results.py")
    text = log_path.read_text(errors="replace")
    text = run_native.INTERRUPTED_CASE_EVENT.sub(
        lambda match: match["message"] + "\n" + match["event"] + " " + match["outcome"], text)
    events = defaultdict(Counter)
    for event in verifier.CASE_EVENT.finditer(text):
        identity = verifier.case_identity(event[2])
        if identity:
            events[identity][event[3].lower()] += 1
    expected = {(TEST_CLASS, case): Counter(started=1, failed=1) if case == BASELINE_CASE
                else Counter(started=1, passed=1) for case in cases}
    errors = [line for line in text.splitlines()
              if re.search(r"error: -\[|XCTAssert\w+ failed", line)]
    return (result.returncode != 0 and dict(events) == expected and bool(errors)
            and all(BASELINE_MESSAGE in line for line in errors))


def native_context(log_path):
    text = log_path.read_text(errors="replace")
    markers = list(re.finditer(r"\b" + CONTEXT_MARKER + r"\s+", text))
    if len(markers) != 1:
        raise ValueError(f"Expected one actual weather process context marker, found {len(markers)}")
    context, _ = json.JSONDecoder().raw_decode(text[markers[0].end():])
    if (not isinstance(context, dict) or not isinstance(context.get("documents"), str)
            or not isinstance(context.get("bundleIdentifier"), str)):
        raise ValueError("The native weather process context must identify its Documents path and bundle ID")
    if context["bundleIdentifier"] != HOST_BUNDLE_ID:
        raise ValueError("The weather UIKit tests did not execute inside their real UIApplication host")
    documents = Path(context["documents"])
    if not documents.is_absolute() or not documents.is_dir():
        raise ValueError("The actual weather process Documents directory does not exist")
    return context


def collect_images(log_path, evidence):
    collector = load_module("weather_ui_probe_images", ROOT / "mikshat/tests/weather-data/collect-native-images.py")
    # The bridge reports the exact same Foundation Documents lookup used by the
    # unchanged screenshot method, inside the real UIApplication host.
    context = native_context(log_path)
    documents = Path(context["documents"])
    report = collector.image_manifest(documents)
    report["testRunnerBundleID"] = context["bundleIdentifier"]
    report["testRunnerDocuments"] = str(documents)
    target = evidence / "images"
    target.mkdir()
    for name in report["names"]:
        shutil.copy2(documents / name, target / name)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--language", choices=("en", "ar"), default="en")
    parser.add_argument("--controller-ref", help="Diagnostic only: snapshot this git revision's real controller")
    parser.add_argument("--diagnose-baseline", action="store_true",
                        help="Record a historical controller's known initial clipping failure or non-reproduction; never release gating")
    options = parser.parse_args()
    if options.diagnose_baseline and (options.language != "en" or not options.controller_ref):
        parser.error("The baseline check requires English and an explicit historical controller ref")
    evidence = options.output_dir.resolve()
    evidence.mkdir(parents=True, exist_ok=True)
    udid = None
    cases = []
    stages = ProbeStages(evidence, PREFLIGHT_BUDGET_SECONDS)
    summary = {
        "passed": False, "language": options.language,
        "diagnosticBaseline": options.diagnose_baseline,
        "sourceHead": os.environ.get("CM_COMMIT") or os.environ.get("GITHUB_SHA"),
        "controllerRevision": options.controller_ref or "working-tree",
        "budgetsSeconds": {"preflight": PREFLIGHT_BUDGET_SECONDS, "simulatorStartup": STARTUP_BUDGET_SECONDS,
                           "xcodebuild": XCODEBUILD_BUDGET_SECONDS, "cleanupPerCommand": CLEANUP_COMMAND_SECONDS,
                           "simulatorCommands": STARTUP_LIMITS},
        "scope": "Actual production weather controller, data/repository, seven unchanged UIKit tests and exact viewport helper in a real UIApplication test host on an isolated iOS simulator; actual localization resources and production palette; injected forecast fixtures, no live weather or full-map-app assertion",
    }
    try:
        stages.install_signal_handlers()
        toolchain = stages.output("toolchain", ["xcodebuild", "-version"])
        (evidence / "toolchain.txt").write_text(toolchain + "\n")
        if "Xcode 27.0" not in toolchain:
            raise RuntimeError("The weather UIKit preflight requires Xcode 27.0")
        runtimes = json.loads(stages.output("runtimes", ["xcrun", "simctl", "list", "--json", "runtimes"]))["runtimes"]
        matching = [runtime for runtime in runtimes if runtime.get("isAvailable")
                    and runtime.get("version") == "27.0" and "iOS" in runtime.get("identifier", "")]
        if len(matching) != 1:
            raise RuntimeError("Exactly one available iOS 27.0 runtime is required")
        with temporary_project_directory(summary) as temporary:
            project_directory = Path(temporary)
            cases, manifest, host = prepare_project(project_directory, options.language, options.controller_ref, stages)
            project = Path(host["project"])
            (evidence / "source-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
            (evidence / "required-cases.json").write_text(json.dumps({TEST_CLASS: cases}, indent=2) + "\n")
            (evidence / "host-project.json").write_text(json.dumps(host, indent=2) + "\n")
            for relative in host["generatedSHA256"]:
                copied = evidence / "host-project" / relative
                copied.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(project_directory / relative, copied)
            listing = json.loads(stages.output("project-list", ["xcodebuild", "-project", str(project), "-list", "-json"],
                                               cwd=project_directory, timeout=60))
            (evidence / "project-schemes.json").write_text(json.dumps(listing, indent=2) + "\n")
            schemes = listing.get("workspace", listing.get("project", listing)).get("schemes", [])
            if MODULE not in schemes:
                raise RuntimeError("The actual hosted weather project did not expose its expected test scheme")
            stages.phase = "simulator-startup"
            startup_budget = stages.budget(STARTUP_BUDGET_SECONDS)
            if startup_budget <= 2 * STARTUP_LIMITS["cleanup_timeout"]:
                raise ProbeDeadlineError("Insufficient remaining preflight budget for simulator startup and owned-device cleanup")
            stages.record("startup-begin", timeoutSeconds=startup_budget)
            udid = create_booted_simulator("Mikshat Weather UI Preflight",
                                           "com.apple.CoreSimulator.SimDeviceType.iPhone-16",
                                           matching[0]["identifier"], evidence / "simulator-boot",
                                           total_timeout=startup_budget, **STARTUP_LIMITS)
            stages.record("startup-finished", udid=udid)
            (evidence / "simulator.json").write_text(json.dumps({"udid": udid, "runtime": matching[0]}, indent=2) + "\n")
            command = [
                "xcodebuild", "test", "-project", str(project), "-scheme", MODULE, "-configuration", "Debug",
                "-sdk", "iphonesimulator", "-destination", "id=" + udid,
                "-destination-timeout", "120", "-derivedDataPath", str(project_directory / "DerivedData"),
                "-resultBundlePath", str(evidence / "WeatherUITests.xcresult"),
                "-collect-test-diagnostics", "never",
                "-testLanguage", options.language, "-testRegion", "SA" if options.language == "ar" else "US",
                "-parallel-testing-enabled", "NO", "-maximum-concurrent-test-simulator-destinations", "1",
                "-test-timeouts-enabled", "YES", "-default-test-execution-time-allowance", "60",
                "-maximum-test-execution-time-allowance", "90", "-disableAutomaticPackageResolution",
                "ARCHS=" + os.uname().machine, "ONLY_ACTIVE_ARCH=YES",
                "CODE_SIGNING_REQUIRED=NO", "CODE_SIGNING_ALLOWED=NO",
            ]
            (evidence / "command.json").write_text(json.dumps(command, indent=2) + "\n")
            log_path = evidence / "xcodebuild-weather-ui.log"
            result = stages.run("xcodebuild-tests", command, XCODEBUILD_BUDGET_SECONDS,
                                cwd=project_directory, check=False, log_name=log_path.name)
            summary["commandExitStatus"] = result.returncode
            summary["nativeExecution"] = run_native.analyze(log_path, {TEST_CLASS: cases})
            summary["classification"] = "nativeTestsPassed" if summary["nativeExecution"]["passed"] else "nativeTestsFailed"
            stages.phase = "collect-images"
            stages.record("images-begin")
            stages.budget(30)
            summary["nativeImages"] = collect_images(log_path, evidence)
            stages.record("images-finished")
            if options.diagnose_baseline:
                summary["baselineFailureReproduced"] = baseline_failure_is_exact(log_path, cases, result)
                summary["baselineNotReproduced"] = (result.returncode == 0 and summary["nativeExecution"]["passed"])
                summary["passed"] = ((summary["baselineFailureReproduced"] or summary["baselineNotReproduced"])
                                     and summary["nativeImages"]["passed"])
            else:
                summary["passed"] = (result.returncode == 0 and summary["nativeExecution"]["passed"]
                                     and summary["nativeImages"]["passed"])
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError, KeyboardInterrupt) as error:
        summary["passed"] = False
        summary["error"] = str(error)
        if summary.get("classification") == "nativeTestsPassed":
            summary["classification"] = "nativeEvidenceFailed"
        summary.setdefault("classification", "interrupted" if isinstance(error, KeyboardInterrupt) else
                           "commandTimedOut" if isinstance(error, subprocess.TimeoutExpired) else
                           "budgetExhausted" if isinstance(error, ProbeDeadlineError) else
                           "startupFailed" if stages.phase == "simulator-startup" else "probeFailed")
        stages.record("probe-failed", reason=type(error).__name__, message=str(error))
    finally:
        summary["lastPhase"] = stages.phase
        log_path = evidence / "xcodebuild-weather-ui.log"
        if cases and log_path.exists() and "nativeExecution" not in summary:
            summary["nativeExecution"] = run_native.analyze(log_path, {TEST_CLASS: cases})
        if udid:
            for action in ("shutdown", "delete"):
                try:
                    stages.run("cleanup-" + action, ["xcrun", "simctl", action, udid],
                               CLEANUP_COMMAND_SECONDS, check=False, cleanup=True)
                except (OSError, RuntimeError, subprocess.SubprocessError) as error:
                    summary.setdefault("cleanupErrors", []).append(str(error))
        summary["elapsedSeconds"] = round(time.monotonic() - stages.started, 3)
        stages.record("probe-finished", passed=summary["passed"], classification=summary.get("classification"))
        (evidence / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
        print(json.dumps(summary), flush=True)
        stages.close()
    if not summary["passed"]:
        log_path = evidence / "xcodebuild-weather-ui.log"
        if log_path.exists():
            print(log_path.read_text(errors="replace")[-18000:], flush=True)
        raise SystemExit("The actual weather UIKit preflight did not establish the required result")


if __name__ == "__main__":
    main()
