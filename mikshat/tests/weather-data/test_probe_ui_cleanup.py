import contextlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock


SPEC = importlib.util.spec_from_file_location("weather_ui_cleanup_probe", Path(__file__).with_name("probe_ui.py"))
PROBE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PROBE)


class WeatherUIProbeCleanupTests(unittest.TestCase):
    def run_with_cleanup_failure(self, body_error=None):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            evidence = root / "evidence"
            cases = [f"testFixture{index}" for index in range(7)]
            lines = []
            for case in cases[:1] if body_error else cases:
                identity = f"-[Probe.{PROBE.TEST_CLASS} {case}]"
                lines.append(f"Test Case '{identity}' started.")
                if not body_error:
                    lines.append(f"Test Case '{identity}' passed (0.1 seconds).")
            if not body_error:
                lines += ["Executed 7 tests, with 0 failures", "** TEST SUCCEEDED **"]

            def run(stages, label, arguments, timeout, **kwargs):
                stages.phase = label
                if label == "xcodebuild-tests":
                    (evidence / "xcodebuild-weather-ui.log").write_text("\n".join(lines))
                    if body_error:
                        raise body_error
                return subprocess.CompletedProcess(arguments, 0)

            cleanup_error = OSError(66, "Directory not empty", str(root / "project" / "DerivedData"))
            directory = mock.Mock()
            directory.name = str(root / "project")
            directory.cleanup.side_effect = cleanup_error
            runtime = {"isAvailable": True, "version": "27.0",
                       "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-0"}
            outputs = ["Xcode 27.0", json.dumps({"runtimes": [runtime]}),
                       json.dumps({"project": {"schemes": [PROBE.MODULE]}})]
            host = {"project": str(root / "project"), "generatedSHA256": {}}
            with contextlib.ExitStack() as stack:
                stack.enter_context(mock.patch.object(PROBE.sys, "argv",
                                                       ["probe_ui.py", "--output-dir", str(evidence)]))
                stack.enter_context(mock.patch.object(PROBE.tempfile, "TemporaryDirectory", return_value=directory))
                stack.enter_context(mock.patch.object(PROBE, "prepare_project", return_value=(cases, {}, host)))
                stack.enter_context(mock.patch.object(PROBE, "create_booted_simulator", return_value="owned-simulator"))
                stack.enter_context(mock.patch.object(PROBE, "collect_images", return_value={"passed": True}))
                stack.enter_context(mock.patch.object(PROBE.ProbeStages, "install_signal_handlers"))
                stack.enter_context(mock.patch.object(PROBE.ProbeStages, "output", side_effect=outputs))
                stack.enter_context(mock.patch.object(PROBE.ProbeStages, "run", autospec=True, side_effect=run))
                stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
                with self.assertRaises(SystemExit):
                    PROBE.main()
            directory.cleanup.assert_called_once_with()
            summary = json.loads((evidence / "summary.json").read_text())
            phases = [json.loads(line) for line in (evidence / "phases.jsonl").read_text().splitlines()]
            self.assertEqual(summary["cleanupErrors"], [str(cleanup_error)])
            self.assertFalse(summary["passed"])
            return summary, phases, cleanup_error

    def test_body_timeout_or_interruption_remains_primary_when_directory_cleanup_fails(self):
        for error, classification in ((subprocess.TimeoutExpired(["xcodebuild", "test"], 480), "commandTimedOut"),
                                      (KeyboardInterrupt("Received signal 15 during xcodebuild-tests"), "interrupted")):
            with self.subTest(error=type(error).__name__):
                summary, phases, _ = self.run_with_cleanup_failure(error)
                self.assertEqual(summary["error"], str(error))
                self.assertEqual(summary["classification"], classification)
                self.assertEqual(summary["lastPhase"], "xcodebuild-tests")
                self.assertEqual(summary["nativeExecution"]["casesStarted"], 1)
                self.assertEqual(summary["nativeExecution"]["expectedTotal"], 7)
                self.assertFalse(summary["nativeExecution"]["passed"])
                failures = [phase for phase in phases if phase["event"] == "probe-failed"]
                self.assertEqual([phase["reason"] for phase in failures], [type(error).__name__])

    def test_cleanup_failure_after_successful_tests_keeps_the_preflight_failed(self):
        summary, phases, error = self.run_with_cleanup_failure()
        self.assertEqual(summary["error"], str(error))
        self.assertEqual(summary["classification"], "nativeEvidenceFailed")
        self.assertEqual(summary["nativeExecution"]["casesStarted"], 7)
        self.assertTrue(summary["nativeExecution"]["passed"])
        self.assertTrue(summary["nativeImages"]["passed"])
        self.assertFalse(phases[-1]["passed"])


if __name__ == "__main__":
    unittest.main()
