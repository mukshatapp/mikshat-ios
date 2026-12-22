#!/usr/bin/env python3
"""Run the production Foundation rain/imagery models and their actual XCTest cases."""
from pathlib import Path
import os
import re
import shutil
import subprocess
import sys
import tempfile


def run_macos_tests(root, temporary, swiftc, test_source, production):
    # Follow subscriptions/run.sh: SwiftPM supplies the selected Xcode's XCTest
    # framework, Swift support libraries and runtime search paths on macOS.
    tests = temporary / "Tests/MikshatRainImageryTests"
    tests.mkdir(parents=True)
    for source in production:
        (tests / Path(source).name).write_bytes((root / source).read_bytes())
    (tests / "MikshatRainImageryTests.swift").write_text(test_source)
    (temporary / "Package.swift").write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(
  name: "MikshatRainImagery",
  platforms: [.macOS(.v12)],
  targets: [.testTarget(name: "MikshatRainImageryTests")],
  swiftLanguageVersions: [.v5]
)
''')
    environment = dict(os.environ, SWIFT_EXEC=swiftc)
    swift = str(Path(swiftc).with_name("swift"))
    for configuration in ("release", "debug"):
        subprocess.run([swift, "test", "--package-path", str(temporary), "--configuration", configuration],
                       cwd=root, env=environment, check=True)


def main():
    root = Path(__file__).resolve().parents[3]
    swiftc = os.environ.get("SWIFTC") or shutil.which("swiftc")
    if not swiftc:
        raise SystemExit("swiftc is required; set SWIFTC to the selected macOS/Linux toolchain")
    test_source = (root / "iphone/Maps/Tests/UI/SearchOnMapTests/MikshatRainImageryTests.swift").read_text()
    test_source = test_source.replace("@testable import Organic_Maps__Debug_", "")
    names = re.findall(r"  func (test\w+)\(\)(?: throws)?", test_source)
    if len(names) != 10 or len(set(names)) != 10:
        raise SystemExit("Expected all ten rain/imagery XCTest cases; update this runner when adding tests")
    entries = ",\n".join(f'    ("{name}", MikshatRainImageryTests.{name})' for name in names)
    production = [
        "iphone/Maps/UI/Mikshat/MikshatMapImagery.swift",
        "iphone/Maps/UI/Mikshat/Weather/MikshatRainData.swift",
        "iphone/Maps/UI/Mikshat/Weather/MikshatWeatherData.swift",
        "iphone/Maps/UI/Mikshat/Weather/MikshatWeatherForecast.swift",
    ]
    with tempfile.TemporaryDirectory(prefix="mikshat-rain-imagery-tests-") as temporary:
        temporary = Path(temporary)
        if sys.platform == "darwin":
            run_macos_tests(root, temporary, swiftc, test_source, production)
            return
        runner = temporary / "RainImageryTests.swift"
        runner.write_text(test_source + "\n@main struct RainImageryTestMain {\n"
                          + "  static func main() { XCTMain([testCase([\n"
                          + entries + "\n  ])]) }\n}\n")
        for configuration, flags in (("release", []), ("debug", ["-D", "DEBUG"])):
            executable = temporary / ("rain-imagery-tests-" + configuration)
            subprocess.run([swiftc, "-parse-as-library", "-swift-version", "5", *flags, "-module-cache-path",
                            os.environ.get("SWIFT_MODULE_CACHE_PATH", str(temporary / "module-cache")),
                            *(str(root / source) for source in production), str(runner), "-o", str(executable)],
                           cwd=root, check=True)
            subprocess.run([str(executable)], cwd=root, check=True)


if __name__ == "__main__":
    main()
