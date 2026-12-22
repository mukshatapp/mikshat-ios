from contextlib import ExitStack, redirect_stdout
import io
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
from types import SimpleNamespace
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
        self.assertEqual(sum(map(len, cases.values())), 392)
        expected = {
            "SearchHistoryOnlyTests": 15,
            "MikshatMeasurementTests": 5,
            "MikshatObservationsTests": 14,
            "MikshatOfflineWeatherTests": 3,
            "MikshatPrayerTimesViewTests": 6,
            "MikshatRainImageryTests": 10,
            "MikshatTypographyTests": 6,
            "MikshatOutdoorIntegrationTests": 8,
        }
        for name, count in expected.items():
            with self.subTest(suite=name):
                self.assertEqual(len(cases[name]), count)


class NativeHostPreparationTests(unittest.TestCase):
    def test_installs_the_verified_host_then_grants_location_on_the_isolated_device(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            derived, app = directory / "derived", directory / "host.app"
            events = []
            with patch.object(run_native.native, "compiled_outputs", return_value=(None, None, app)) as compiled, patch.object(
                    run_native.native, "install_app", side_effect=lambda *args: events.append(("install", args))) as install, patch.object(
                    run_native.native, "command", side_effect=lambda args, **kwargs: events.append(("command", args))) as command:
                report = run_native.prepare_host("isolated-udid", derived, directory)
            compiled.assert_called_once_with(derived, production=True)
            install.assert_called_once_with("isolated-udid", app, directory)
            command.assert_called_once_with(
                ["xcrun", "simctl", "privacy", "isolated-udid", "grant", "location", run_native.native.BUNDLE],
                capture_output=True, timeout=30)
            self.assertEqual([event[0] for event in events], ["install", "command"])
            self.assertTrue(report["installed"])
            self.assertTrue(report["locationGrantCommandSucceeded"])
            self.assertEqual(json.loads((directory / "host-preparation.json").read_text()), report)

    def test_invalid_compiled_host_blocks_installation_and_permission_changes(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            with patch.object(run_native.native, "compiled_outputs", side_effect=RuntimeError("wrong host")), patch.object(
                    run_native.native, "install_app") as install, patch.object(run_native.native, "command") as command:
                with self.assertRaisesRegex(RuntimeError, "wrong host"):
                    run_native.prepare_host("isolated-udid", directory / "derived", directory)
            install.assert_not_called()
            command.assert_not_called()
            self.assertFalse(json.loads((directory / "host-preparation.json").read_text())["installed"])

    def test_failed_install_never_grants_location(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            with patch.object(run_native.native, "compiled_outputs", return_value=(None, None, directory / "host.app")), patch.object(
                    run_native.native, "install_app", side_effect=RuntimeError("install failed")), patch.object(
                    run_native.native, "command") as command:
                with self.assertRaisesRegex(RuntimeError, "install failed"):
                    run_native.prepare_host("isolated-udid", directory / "derived", directory)
            command.assert_not_called()
            self.assertFalse(json.loads((directory / "host-preparation.json").read_text())["locationGrantCommandSucceeded"])

    def test_permission_failure_remains_a_failure_with_no_successful_preparation_record(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            with patch.object(run_native.native, "compiled_outputs", return_value=(None, None, directory / "host.app")), patch.object(
                    run_native.native, "install_app"), patch.object(
                    run_native.native, "command", side_effect=subprocess.CalledProcessError(1, ["simctl", "privacy"])):
                with self.assertRaises(subprocess.CalledProcessError):
                    run_native.prepare_host("isolated-udid", directory / "derived", directory)
            report = json.loads((directory / "host-preparation.json").read_text())
            self.assertTrue(report["installed"])
            self.assertFalse(report["locationGrantCommandSucceeded"])


class CarPlayNativeImageLanguageTests(unittest.TestCase):
    def run_collection(self, language, manifests, preparation_error=None):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            directory = root / "evidence"
            derived = root / "derived"
            products = derived / "Build/Products"
            products.mkdir(parents=True)
            plan = {"CommandLineArguments": []}
            (products / "OMaps.xctestrun").write_bytes(plistlib.dumps(plan))
            runtime = {"isAvailable": True, "version": "27.0",
                       "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-0"}
            collector_commands = []
            events = []

            def prepare_host(*args):
                events.append("prepare")
                if preparation_error:
                    raise preparation_error
                return {"installed": True, "locationGrantCommandSucceeded": True}

            def process(arguments, **kwargs):
                if arguments[:2] == ["xcodebuild", "test-without-building"]:
                    events.append("test")
                return SimpleNamespace(returncode=0)

            def output(arguments):
                return "Xcode 27.0" if arguments == ["xcodebuild", "-version"] else json.dumps({"runtimes": [runtime]})

            def command(arguments, **kwargs):
                if arguments[:2] == ["xcodebuild", "build-for-testing"]:
                    return
                if arguments[1].endswith("weather-data/collect-native-images.py"):
                    kwargs["stdout"].write(json.dumps({"nativeWeatherImages": 51, "passed": True}) + "\n")
                elif arguments[1].endswith("carplay/collect_native_images.py"):
                    collector_commands.append(arguments)
                    for manifest in manifests:
                        kwargs["stdout"].write("MIKSHAT_CARPLAY_IMAGE_MANIFEST " + json.dumps(manifest) + "\n")
                else:
                    self.fail("Unexpected native command: " + str(arguments))

            with ExitStack() as stack:
                stack.enter_context(patch.object(sys, "argv", ["run_native.py", "--language", language,
                                                                  "--output-dir", str(directory),
                                                                  "--derived-data", str(derived)]))
                stack.enter_context(patch.object(run_native, "required_cases", return_value={"FixtureTests": ["testPass"]}))
                stack.enter_context(patch.object(run_native.native, "output", side_effect=output))
                stack.enter_context(patch.object(run_native.native, "command", side_effect=command))
                stack.enter_context(patch.object(run_native, "create_booted_simulator", return_value="test-udid"))
                stack.enter_context(patch.object(run_native, "native_target", return_value=plan))
                stack.enter_context(patch.object(run_native, "localized_plan", return_value=plan))
                stack.enter_context(patch.object(run_native, "prepare_host", side_effect=prepare_host))
                stack.enter_context(patch.object(run_native.subprocess, "run", side_effect=process))
                stack.enter_context(patch.object(run_native, "analyze", return_value={"passed": True}))
                settings = stack.enter_context(patch.object(run_native, "collect_settings_images", return_value=["settings"]))
                outdoor = stack.enter_context(patch.object(run_native, "collect_outdoor_images", return_value={"passed": True}))
                stack.enter_context(redirect_stdout(io.StringIO()))
                try:
                    run_native.main()
                except SystemExit as error:
                    self.assertIn("did not establish", str(error))
                report = json.loads((directory / "summary.json").read_text())
            self.assertEqual(events, ["prepare"] if preparation_error else ["prepare", "test"])
            self.assertEqual(len(collector_commands), 0 if preparation_error else 1)
            if collector_commands:
                self.assertEqual(collector_commands[0][-2:], ["--language", language])
            return report, settings.called, outdoor.called

    def test_collector_receives_requested_language_and_matching_manifest_passes(self):
        for language in ("ar", "en"):
            with self.subTest(language=language):
                manifest = {"passed": True, "language": language}
                report, settings, outdoor = self.run_collection(language, [manifest])
                self.assertTrue(report["passed"], report)
                self.assertTrue(report["nativeCarPlayImagesVerified"])
                self.assertEqual(report["nativeCarPlayImages"], manifest)
                self.assertTrue(settings)
                self.assertTrue(outdoor)

    def test_wrong_missing_duplicate_and_failed_language_manifests_block_evidence(self):
        for language, other in (("ar", "en"), ("en", "ar")):
            valid = {"passed": True, "language": language}
            cases = ([{"passed": True, "language": other}], [{"passed": True}], [],
                     [valid, valid], [{"passed": False, "language": language}])
            for manifests in cases:
                with self.subTest(language=language, manifests=manifests):
                    report, settings, outdoor = self.run_collection(language, manifests)
                    self.assertFalse(report["passed"], report)
                    self.assertTrue(report["nativeExecution"]["passed"])
                    self.assertEqual(report["classification"], "nativeEvidenceFailed")
                    self.assertIn("native CarPlay component image manifest", report["error"])
                    self.assertNotIn("nativeCarPlayImagesVerified", report)
                    self.assertFalse(settings)
                    self.assertFalse(outdoor)

    def test_failed_host_preparation_never_starts_xctest_or_collects_success_evidence(self):
        report, settings, outdoor = self.run_collection(
            "ar", [{"passed": True, "language": "ar"}], RuntimeError("location preparation failed"))
        self.assertFalse(report["passed"])
        self.assertEqual(report["classification"], "infrastructureFailed")
        self.assertNotIn("nativeExecution", report)
        self.assertFalse(settings)
        self.assertFalse(outdoor)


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
