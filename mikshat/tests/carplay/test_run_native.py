from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

import run_native


IDENTITY = "-[OMapsTests.CarPlayServiceTests testPanDirectionOffset]"
NSLOG = (
    "2026-11-28 12:08:13.272774+0000 Organic Maps (Debug)[54404:137352] [OM] "
    "I(4) 82.15433 map/bookmark_helpers.cpp:690 SaveKmlFileSafe(): "
    "Save kml file of type FileType [.kml] to /tmp/bookmarks/CarPlayTests.kml"
)
START = f"Test Case '{IDENTITY}' started.\n"
PASS = f"Test Case '{IDENTITY}' passed (0.002 seconds).\n"
SUMMARY = "Executed 1 test, with 0 failures (0 unexpected).\n** TEST EXECUTE SUCCEEDED **\n"


class AppNativeInventoryTests(unittest.TestCase):
    def test_outdoor_suites_are_included_in_the_exact_native_inventory(self):
        cases = run_native.required_cases()
        self.assertEqual(len(cases), 36)
        self.assertEqual(sum(map(len, cases.values())), 389)
        expected = {
            "SearchHistoryOnlyTests": 15,
            "MikshatMeasurementTests": 5,
            "MikshatObservationsTests": 14,
            "MikshatOfflineWeatherTests": 3,
            "MikshatPrayerTimesViewTests": 6,
            "MikshatRainImageryTests": 7,
            "MikshatTypographyTests": 6,
            "MikshatOutdoorIntegrationTests": 8,
        }
        for name, count in expected.items():
            with self.subTest(suite=name):
                self.assertEqual(len(cases[name]), count)


class CarPlayNativeResultTests(unittest.TestCase):
    cases = {"CarPlayServiceTests": ["testPanDirectionOffset"]}

    def test_exhausted_boot_recovery_blocks_build_and_native_success(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            real_parent = root / "real-parent"
            real_parent.mkdir()
            linked_parent = root / "linked-parent"
            linked_parent.symlink_to(real_parent, target_is_directory=True)
            runtime = {"isAvailable": True, "version": "27.0",
                       "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-0"}
            def output(arguments):
                return "Xcode 27.0" if arguments == ["xcodebuild", "-version"] else json.dumps({"runtimes": [runtime]})
            for directory in (root / "direct", linked_parent / "output"):
                with self.subTest(directory=directory):
                    with patch.object(sys, "argv", ["run_native.py", "--language", "ar", "--output-dir", str(directory)]), patch.object(
                            run_native, "required_cases", return_value=self.cases), patch.object(
                            run_native.native, "output", side_effect=output), patch.object(
                            run_native, "create_booted_simulator", side_effect=RuntimeError("Simulator boot recovery exhausted")) as boot, patch.object(
                            run_native.native, "command") as command, redirect_stdout(io.StringIO()):
                        with self.assertRaisesRegex(SystemExit, "did not establish"):
                            run_native.main()
                    command.assert_not_called()
                    boot.assert_called_once_with("Mikshat CarPlay ar", "com.apple.CoreSimulator.SimDeviceType.iPhone-16",
                                                 runtime["identifier"], directory.resolve() / "simulator-boot")
                    report = json.loads((directory / "summary.json").read_text())
                    self.assertFalse(report["passed"])
                    self.assertEqual(report["classification"], "infrastructureFailed")
                    self.assertIn("exhausted", report["error"])

    def analyze(self, text):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "xcodebuild-test.log"
            path.write_text(text)
            result = run_native.analyze(path, self.cases)
            self.assertEqual(path.read_text(), text, "The original evidence must remain unchanged")
            return result

    def interrupted(self, outcome="passed (0.002 seconds).", message=NSLOG):
        return f"Test Case '{IDENTITY}'{message}\n {outcome}\n"

    def testRealConcurrentNSLogExampleRetainsOneStartAndPass(self):
        result = self.analyze(START + self.interrupted() + SUMMARY)
        self.assertTrue(result["passed"], result)
        self.assertEqual(result["interruptedCaseEventsNormalized"], 1)
        counts = result["classCounts"]["CarPlayServiceTests"]
        self.assertEqual((counts["uniqueCases"], counts["started"], counts["passed"]), (1, 1, 1))

    def testOrdinaryCompleteEventsAreNotChanged(self):
        result = self.analyze(START + PASS + SUMMARY)
        self.assertTrue(result["passed"], result)
        self.assertEqual(result["interruptedCaseEventsNormalized"], 0)

    def testInterruptedFailuresAndSkipsRemainFailures(self):
        for outcome in ("failed (0.002 seconds).", "skipped.", "cancelled.", "canceled."):
            with self.subTest(outcome=outcome):
                result = self.analyze(START + self.interrupted(outcome) + SUMMARY)
                self.assertFalse(result["passed"], result)
                self.assertEqual(result["interruptedCaseEventsNormalized"], 1)

    def testErrorInThePreservedNSLogStillBlocksSuccess(self):
        message = NSLOG + " Fixture.swift:12: error: -[OMapsTests.CarPlayServiceTests testPanDirectionOffset] assertion failed"
        result = self.analyze(START + self.interrupted(message=message) + SUMMARY)
        self.assertFalse(result["passed"], result)
        self.assertTrue(any("Fixture.swift:12: error:" in line for line in result["testFailures"]))

    def testDuplicatePassIsNotHiddenByNormalization(self):
        result = self.analyze(START + self.interrupted() + PASS + SUMMARY)
        self.assertFalse(result["passed"], result)
        self.assertIn("CarPlayServiceTests.testPanDirectionOffset", result["incompleteOrRepeatedCases"])

    def testDuplicateStartRemainsAFailure(self):
        result = self.analyze(START + START + self.interrupted() + SUMMARY)
        self.assertFalse(result["passed"], result)

    def testMissingStartRemainsAFailure(self):
        result = self.analyze(self.interrupted() + SUMMARY)
        self.assertFalse(result["passed"], result)

    def testMissingTerminalOutcomeRemainsAFailure(self):
        result = self.analyze(START + f"Test Case '{IDENTITY}'{NSLOG}\n" + SUMMARY)
        self.assertFalse(result["passed"], result)
        self.assertEqual(result["interruptedCaseEventsNormalized"], 0)

    def testWrongMethodCannotSatisfyTheRequiredCase(self):
        text = (START + self.interrupted() + SUMMARY).replace("testPanDirectionOffset", "testUnexpected")
        result = self.analyze(text)
        self.assertFalse(result["passed"], result)
        self.assertEqual(result["missingCases"], ["CarPlayServiceTests.testPanDirectionOffset"])
        self.assertEqual(result["unexpectedCases"], ["CarPlayServiceTests.testUnexpected"])

    def testUnexpectedClassRemainsAFailure(self):
        text = (START + self.interrupted() + SUMMARY).replace("CarPlayServiceTests", "OtherTests")
        result = self.analyze(text)
        self.assertFalse(result["passed"], result)
        self.assertEqual(result["unexpectedClasses"], ["OtherTests"])

    def testArbitraryInterruptionDoesNotCreateAnOutcome(self):
        result = self.analyze(START + self.interrupted(message="unrecognized output") + SUMMARY)
        self.assertFalse(result["passed"], result)
        self.assertEqual(result["interruptedCaseEventsNormalized"], 0)

    def testNormalizationDoesNotCrossAnotherTestEvent(self):
        other = "Test Case '-[OMapsTests.CarPlayServiceTests testOther]' passed (0.001 seconds).\n"
        text = START + f"Test Case '{IDENTITY}'{NSLOG}\n" + other + " passed (0.002 seconds).\n" + SUMMARY
        result = self.analyze(text)
        self.assertFalse(result["passed"], result)
        self.assertEqual(result["interruptedCaseEventsNormalized"], 0)

    def testFailureSummaryRemainsAFailure(self):
        result = self.analyze(START + self.interrupted() + SUMMARY.replace("0 failures", "1 failure"))
        self.assertFalse(result["passed"], result)

    def testBuildSuccessAloneCannotPass(self):
        result = self.analyze("** TEST BUILD SUCCEEDED **\n")
        self.assertFalse(result["passed"], result)

    def testPassingAllCasesStillRequiresXcodeToFinish(self):
        result = self.analyze(START + PASS + SUMMARY.replace("** TEST EXECUTE SUCCEEDED **\n", ""))
        self.assertEqual(result["missingCases"], [])
        self.assertEqual(result["testFailures"], [])
        self.assertFalse(result["xcodebuildSucceeded"], result)
        self.assertFalse(result["passed"], result)


if __name__ == "__main__":
    unittest.main()
