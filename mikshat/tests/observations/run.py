#!/usr/bin/env python3
"""Run the actual Foundation observation XCTest suite on a macOS/Linux Swift toolchain."""
from pathlib import Path
import os
import re
import shutil
import subprocess
import tempfile


def main():
    root = Path(__file__).resolve().parents[3]
    swiftc = os.environ.get("SWIFTC") or shutil.which("swiftc")
    if not swiftc:
        raise SystemExit("swiftc is required; set SWIFTC to the selected toolchain executable")
    sources = root / "iphone/Maps/UI/Mikshat/Observations"
    test_source = (root / "iphone/Maps/Tests/Core/MikshatObservationsTests.swift").read_text()
    test_source = test_source.replace("@testable import Organic_Maps__Debug_", "")
    tests = re.findall(r"  func (test\w+)\(\)( async)?(?: throws)?", test_source)
    entries = []
    for name, is_async in tests:
        method = f"MikshatObservationsTests.{name}"
        if is_async:
            method = f"asyncTest({method})"
        entries.append(f'("{name}", {method})')
    with tempfile.TemporaryDirectory(prefix="mikshat-observations-tests-") as temp:
        temp = Path(temp)
        test = temp / "ObservationTests.swift"
        test.write_text(test_source + "\n@main struct ObservationTestMain {\n"
                        + "  static func main() { XCTMain([testCase([\n    "
                        + ",\n    ".join(entries) + "\n  ])]) }\n}\n")
        executable = temp / "observation-tests"
        copied_sources = []
        for name in ["MikshatObservationData.swift", "MikshatObservationClient.swift", "MikshatObservationsStore.swift"]:
            copied = temp / name
            copied.write_bytes((sources / name).read_bytes())
            copied_sources.append(str(copied))
        subprocess.run([swiftc, "-parse-as-library", "-swift-version", "5",
                        "-module-cache-path", os.environ.get("SWIFT_MODULE_CACHE_PATH", str(temp / "module-cache")),
                        *copied_sources, str(test),
                        "-o", str(executable)], cwd=root, check=True)
        subprocess.run([str(executable)], cwd=root, check=True)


if __name__ == "__main__":
    main()
