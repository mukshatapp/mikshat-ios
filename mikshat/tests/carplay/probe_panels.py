#!/usr/bin/env python3
"""Exercise the production CarPlay action factory without building the map app.

The temporary iOS package uses the actual action-factory source and its actual
XCTest methods. Only app localization is stubbed. It does not create a connected
CarPlay display or claim touch-handler execution or vehicle testing.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

import run_native


ROOT = Path(__file__).resolve().parents[3]
MODULE = "MikshatCarPlayActionProbe"
TEST_CLASS = "CarPlayActionTemplatesTests"
TEST_SOURCE = ROOT / "iphone/Maps/Tests/Classes/CarPlay/CarPlayActionTemplatesTests.swift"
SOURCES = (
    ROOT / "iphone/Maps/Core/CarPlay/CarPlayActionTemplates.swift",
)
STUBS = """import Foundation
func L(_ key: String) -> String { key }
"""


def output(arguments, *, cwd=None, timeout=60):
    result = subprocess.run(arguments, cwd=cwd, text=True, capture_output=True,
                            timeout=timeout, check=True)
    return result.stdout.strip()


def prepare_package(directory):
    source = TEST_SOURCE.read_text()
    marker = "@testable import Organic_Maps__Debug_\n"
    if source.count(marker) != 1:
        raise ValueError("Expected one app-module import in the actual action tests")
    cases = re.findall(r"^\s+func\s+(test\w+)\s*\(", source, re.MULTILINE)
    if len(cases) < 12 or len(cases) != len(set(cases)):
        raise ValueError("Expected all unique action source test methods")
    production = directory / "Sources" / MODULE
    tests = directory / "Tests" / (MODULE + "Tests")
    production.mkdir(parents=True)
    tests.mkdir(parents=True)
    manifest = {}
    for path in SOURCES:
        shutil.copy2(path, production / path.name)
        manifest[str(path.relative_to(ROOT))] = hashlib.sha256(path.read_bytes()).hexdigest()
    manifest[str(TEST_SOURCE.relative_to(ROOT))] = hashlib.sha256(TEST_SOURCE.read_bytes()).hexdigest()
    (production / "ApplicationBridges.swift").write_text(STUBS)
    (tests / TEST_SOURCE.name).write_text(source.replace(marker, f"@testable import {MODULE}\n"))
    (directory / "Package.swift").write_text(f"""// swift-tools-version: 5.10
import PackageDescription
let package = Package(
  name: "{MODULE}",
  platforms: [.iOS(.v15)],
  products: [.library(name: "{MODULE}", targets: ["{MODULE}"])],
  targets: [
    .target(name: "{MODULE}"),
    .testTarget(name: "{MODULE}Tests", dependencies: ["{MODULE}"])
  ],
  swiftLanguageVersions: [.v5]
)
""")
    return cases, manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir", type=Path, required=True)
    options = parser.parse_args()
    evidence = options.output_dir.resolve()
    evidence.mkdir(parents=True, exist_ok=True)
    udid = None
    summary = {
        "passed": False,
        "sourceHead": os.environ.get("GITHUB_SHA"),
        "scope": "Actual production native CarPlay bar/grid controls on an isolated iPhone simulator; localization bridge stubbed; no connected CarPlay, touch-handler execution, physical vehicle or map-rendering assertion",
    }
    try:
        toolchain = output(["xcodebuild", "-version"])
        (evidence / "toolchain.txt").write_text(toolchain + "\n")
        if "Xcode 27.0" not in toolchain:
            raise RuntimeError("The native CarPlay action probe requires Xcode 27.0")
        runtimes = json.loads(output(["xcrun", "simctl", "list", "--json", "runtimes"]))["runtimes"]
        matching = [runtime for runtime in runtimes if runtime.get("isAvailable")
                    and runtime.get("version") == "27.0" and "iOS" in runtime.get("identifier", "")]
        if len(matching) != 1:
            raise RuntimeError("Exactly one available iOS 27.0 runtime is required")
        with tempfile.TemporaryDirectory(prefix="mikshat-native-actions-") as temporary:
            package = Path(temporary)
            cases, manifest = prepare_package(package)
            (evidence / "source-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
            (evidence / "required-cases.json").write_text(json.dumps({TEST_CLASS: cases}, indent=2) + "\n")
            listing = json.loads(output(["xcodebuild", "-list", "-json"], cwd=package, timeout=120))
            (evidence / "package-schemes.json").write_text(json.dumps(listing, indent=2) + "\n")
            schemes = listing.get("workspace", listing.get("project", listing)).get("schemes", [])
            if MODULE not in schemes:
                raise RuntimeError("The temporary package did not expose its expected native test scheme")
            udid = output(["xcrun", "simctl", "create", "Mikshat Action Preflight",
                           "com.apple.CoreSimulator.SimDeviceType.iPhone-16", matching[0]["identifier"]])
            (evidence / "simulator.json").write_text(json.dumps({"udid": udid, "runtime": matching[0]}, indent=2) + "\n")
            subprocess.run(["xcrun", "simctl", "boot", udid], check=True, timeout=60)
            subprocess.run(["xcrun", "simctl", "bootstatus", udid, "-b"], check=True, timeout=180)
            command = [
                "xcodebuild", "test", "-scheme", MODULE, "-configuration", "Debug",
                "-sdk", "iphonesimulator", "-destination", "id=" + udid,
                "-destination-timeout", "120", "-derivedDataPath", str(package / "DerivedData"),
                "-resultBundlePath", str(evidence / "ActionTests.xcresult"),
                "-collect-test-diagnostics", "never",
                "-parallel-testing-enabled", "NO", "-maximum-concurrent-test-simulator-destinations", "1",
                "-test-timeouts-enabled", "YES", "-default-test-execution-time-allowance", "60",
                "-maximum-test-execution-time-allowance", "90", "-disableAutomaticPackageResolution",
                "ARCHS=" + os.uname().machine, "ONLY_ACTIVE_ARCH=YES",
                "CODE_SIGNING_REQUIRED=NO", "CODE_SIGNING_ALLOWED=NO",
            ]
            log_path = evidence / "xcodebuild-actions.log"
            with log_path.open("w") as log:
                result = subprocess.run(command, cwd=package, stdout=log, stderr=subprocess.STDOUT,
                                        text=True, timeout=600)
            summary["commandExitStatus"] = result.returncode
            summary["nativeExecution"] = run_native.analyze(log_path, {TEST_CLASS: cases})
            summary["passed"] = result.returncode == 0 and summary["nativeExecution"]["passed"]
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        summary["error"] = str(error)
    finally:
        if udid:
            for action in ("shutdown", "delete"):
                try:
                    subprocess.run(["xcrun", "simctl", action, udid], text=True,
                                   capture_output=True, timeout=60)
                except (OSError, subprocess.SubprocessError) as error:
                    summary.setdefault("cleanupErrors", []).append(str(error))
        (evidence / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
        print(json.dumps(summary), flush=True)
    if not summary["passed"]:
        log_path = evidence / "xcodebuild-actions.log"
        if log_path.exists():
            print(log_path.read_text(errors="replace")[-18000:], flush=True)
        raise SystemExit("The native CarPlay action preflight did not establish every source case passing")


if __name__ == "__main__":
    main()
