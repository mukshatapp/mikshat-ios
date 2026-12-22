import importlib.util
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
from unittest.mock import patch


SPEC = importlib.util.spec_from_file_location("rain_imagery_runner", Path(__file__).with_name("run.py"))
RUNNER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(RUNNER)


class MacOSXCTestSetupTests(unittest.TestCase):
    def test_package_preserves_sources_and_runs_release_then_debug(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "source checkout"
            package = Path(directory) / "temporary package"
            (root / "Models").mkdir(parents=True)
            production = ["Models/First.swift", "Models/Second.swift"]
            for index, source in enumerate(production):
                (root / source).write_bytes(("// original model " + str(index) + "\n").encode())
            test_source = "import XCTest\nfinal class ActualTests: XCTestCase {}\n"
            with patch.object(RUNNER.subprocess, "run") as execute:
                RUNNER.run_macos_tests(root, package, "/selected Xcode/usr/bin/swiftc", test_source, production)
            self.assertEqual(execute.call_count, 2)
            for call, configuration in zip(execute.call_args_list, ("release", "debug")):
                self.assertEqual(call.args[0], ["/selected Xcode/usr/bin/swift", "test", "--package-path",
                                                str(package), "--configuration", configuration])
                self.assertTrue(call.kwargs["check"])
                self.assertEqual(call.kwargs["env"]["SWIFT_EXEC"], "/selected Xcode/usr/bin/swiftc")
            target = package / "Tests/MikshatRainImageryTests"
            for source in production:
                self.assertEqual((target / Path(source).name).read_bytes(), (root / source).read_bytes())
            self.assertEqual((target / "MikshatRainImageryTests.swift").read_text(), test_source)
            self.assertIn("platforms: [.macOS(.v12)]", (package / "Package.swift").read_text())

    def test_macos_path_keeps_all_ten_actual_cases_without_a_custom_main(self):
        with patch.dict(RUNNER.os.environ, {"SWIFTC": "/selected/swiftc"}, clear=True), \
                patch.object(RUNNER.sys, "platform", "darwin"), \
                patch.object(RUNNER, "run_macos_tests") as package_runner, \
                patch.object(RUNNER.subprocess, "run") as direct_compiler:
            RUNNER.main()
        direct_compiler.assert_not_called()
        package_runner.assert_called_once()
        source = package_runner.call_args.args[3]
        cases = re.findall(r"  func (test\w+)\(\)(?: throws)?", source)
        self.assertEqual(len(cases), 10)
        self.assertEqual(len(set(cases)), 10)
        self.assertNotIn("@main", source)
        self.assertNotIn("@testable import Organic_Maps__Debug_", source)

    def test_package_failure_remains_a_failure(self):
        with tempfile.TemporaryDirectory() as directory, \
                patch.object(RUNNER.subprocess, "run", side_effect=subprocess.CalledProcessError(1, ["swift", "test"])):
            with self.assertRaises(subprocess.CalledProcessError):
                RUNNER.run_macos_tests(Path(directory), Path(directory) / "package", "/selected/swiftc", "import XCTest", [])


if __name__ == "__main__":
    unittest.main()
