import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock


SPEC = importlib.util.spec_from_file_location("weather_evidence_report", Path(__file__).with_name("report_ui_evidence.py"))
REPORT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(REPORT)


class WeatherEvidenceReportTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.evidence = self.root / "evidence"
        self.evidence.mkdir()

    def write_summary(self, passed=False, **fields):
        value = {"passed": passed, "sourceHead": "tested-sha", "lastPhase": "xcodebuild-tests",
                 "classification": "nativeTestsPassed" if passed else "nativeTestsFailed", **fields}
        (self.evidence / "summary.json").write_text(json.dumps(value))

    def test_abrupt_stop_uses_last_valid_journal_without_inventing_outcome_or_case_counts(self):
        (self.evidence / "phases.jsonl").write_text(
            json.dumps({"event": "command-progress", "phase": "xcodebuild-tests", "elapsedSeconds": 710})
            + '\n{"event":"command-interru')
        report, complete = REPORT.build_report(self.evidence, "workflow-sha")
        self.assertFalse(complete)
        self.assertIn("Probe outcome: UNKNOWN", report)
        self.assertIn("Native cases started/expected: UNKNOWN / UNKNOWN", report)
        self.assertIn("command-progress; phase=xcodebuild-tests; elapsed=710", report)
        self.assertIn("'invalidTailRecords': 1", report)
        self.assertNotIn("Probe reported passed: true", report)

    def test_failed_summary_preserves_assertions_and_failure_phase_before_later_cleanup(self):
        self.write_summary(error="XCTAssertTrue failed: clipped attribution", nativeExecution={
            "casesStarted": 7, "expectedTotal": 7,
            "executionCounts": [{"executed": 7, "skipped": 0, "failures": 12}]})
        (self.evidence / "phases.jsonl").write_text(json.dumps({
            "event": "command-finished", "phase": "cleanup-delete", "elapsedSeconds": 760}) + "\n")
        original = (self.evidence / "summary.json").read_bytes()
        report, complete = REPORT.build_report(self.evidence)
        self.assertTrue(complete)
        self.assertIn("Probe reported passed: false", report)
        self.assertIn("Failure/final phase: xcodebuild-tests", report)
        self.assertIn("phase=cleanup-delete", report)
        self.assertIn("Native cases started/expected: 7 / 7", report)
        self.assertIn("Last XCTest totals (executed/skipped/failures): 7 / 0 / 12", report)
        self.assertIn("clipped attribution", report)
        self.assertEqual((self.evidence / "summary.json").read_bytes(), original)

    def test_outer_log_tail_retains_all_six_assertions_after_large_boot_log(self):
        assertions = [
            f"XCTAssertTrue failed - Clipped weather.attribution (12.0, {550 + index}.0, 296.0, 20.0) "
            f"outside (0.0, 0.0, 320.0, 568.0): compact-phone-rotation-{index}"
            for index in range(6)
        ]
        failures = ["/private/var/folders/" + "generated-project/" * 20
                    + "MikshatWeatherViewTests.swift:99: error: -[WeatherTests testNativeScreenshots] : "
                    + assertion for assertion in assertions]
        self.write_summary(nativeExecution={"casesStarted": 7, "expectedTotal": 7,
                                            "executionCounts": [{"executed": 7, "skipped": 0, "failures": 6}],
                                            "testFailures": failures})
        (self.evidence / "xcodebuild-weather-ui.log").write_text("\n".join(failures))
        boot = self.evidence / "simulator-boot"
        boot.mkdir()
        (boot / "attempt-1-bootstatus.log").write_text("Waiting on Data Migration\n" * 1000 + "Finished boot\n")
        output = io.StringIO()
        with mock.patch.dict(os.environ, {"GITHUB_SHA": "workflow-sha"}, clear=True), contextlib.redirect_stdout(output):
            self.assertEqual(REPORT.main(["--output-dir", str(self.evidence)]), 0)
        tail = output.getvalue().encode("utf-8")[-3500:].decode("utf-8")
        for text in ("Workflow source: workflow-sha", "Probe source: tested-sha", "Probe reported passed: false",
                     "Classification: nativeTestsFailed", "Native cases started/expected: 7 / 7",
                     "Last XCTest totals (executed/skipped/failures): 7 / 0 / 6", *assertions):
            self.assertIn(text, tail)
        report = (self.evidence / "evidence-report.txt").read_text()
        self.assertIn(failures[0], report)
        self.assertLess(report.index("Finished boot"), report.index("### Final weather UIKit result"))
        self.assertNotIn("omitted", tail)

    def test_complete_passing_report_records_evidence_without_promoting_an_inventory(self):
        self.write_summary(True, nativeExecution={"casesStarted": 7, "expectedTotal": 7,
                                                  "executionCounts": [{"executed": 7, "skipped": 0, "failures": 0}]},
                           nativeImages={"nativeWeatherImages": 51})
        with mock.patch.dict(os.environ, {}, clear=True), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(REPORT.main(["--output-dir", str(self.evidence)]), 0)
        report = (self.evidence / "evidence-report.txt").read_text()
        self.assertIn("Probe reported passed: true", report)
        self.assertIn("Weather images recorded: 51", report)
        self.assertIn("a case inventory is not execution evidence", report)

    def test_invalid_summaries_remain_unknown_and_incomplete_report_fails_closed(self):
        boot = self.evidence / "simulator-boot"
        boot.mkdir()
        (boot / "attempt-1-bootstatus.log").write_text("Waiting on Data Migration\n" * 1000)
        for data in (b'{"passed":', b'[]', b'{"passed":"true"}', b' ' * (REPORT.JSON_LIMIT + 1)):
            with self.subTest(data_size=len(data)):
                (self.evidence / "summary.json").write_bytes(data)
                with mock.patch.dict(os.environ, {}, clear=True), contextlib.redirect_stdout(io.StringIO()):
                    self.assertEqual(REPORT.main(["--output-dir", str(self.evidence)]), 1)
                report = (self.evidence / "evidence-report.txt").read_text()
                self.assertIn("Probe outcome: UNKNOWN", report[-3500:])
                self.assertIn("UNKNOWN / UNKNOWN", report[-3500:])

    def test_terminal_result_bounds_multibyte_failures_and_escapes_stdout_commands(self):
        self.write_summary(sourceHead="ع" * 1000, classification="ع" * 1000, error="ع" * 1000,
                           nativeExecution={"casesStarted": 7, "expectedTotal": 7,
                                            "testFailures": ["##[error]::error::" + "ع" * 1000] * 30})
        output = io.StringIO()
        with mock.patch.dict(os.environ, {}, clear=True), contextlib.redirect_stdout(output):
            self.assertEqual(REPORT.main(["--output-dir", str(self.evidence)]), 0)
        stdout = output.getvalue()
        terminal = stdout[stdout.index("Weather evidence | ### Final weather UIKit result"):]
        self.assertLessEqual(len(terminal.encode("utf-8")), REPORT.TERMINAL_RESULT_LIMIT)
        self.assertIn("[truncated]", terminal)
        self.assertIn("Additional failure records omitted:", terminal)
        self.assertNotIn("##[", stdout)
        self.assertTrue(all(line.startswith("Weather evidence | ") for line in stdout.splitlines()))

    def test_cli_publishes_before_artifacts_and_untrusted_logs_cannot_become_commands(self):
        log = "::error::injected annotation\n##[error]legacy annotation\n```\nmalformed log payload\n"
        (self.evidence / "xcodebuild-weather-ui.log").write_text(log)
        summary = self.root / "step-summary.md"
        summary.write_text("Existing step summary\n")
        environment = dict(os.environ, GITHUB_STEP_SUMMARY=str(summary), GITHUB_SHA="workflow-sha")
        result = subprocess.run([sys.executable, str(Path(REPORT.__file__)), "--output-dir", str(self.evidence)],
                                env=environment, capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 1)
        self.assertTrue(all(line.startswith("Weather evidence | ") for line in result.stdout.splitlines()))
        self.assertNotIn("\n::error::", result.stdout)
        self.assertNotIn("##[", result.stdout)
        self.assertIn("##\\[error]legacy annotation", result.stdout)
        published = summary.read_text()
        self.assertTrue(published.startswith("Existing step summary\n"))
        self.assertIn("Workflow source: workflow-sha", published)
        self.assertIn("````text\n" + log, published)
        self.assertTrue((self.evidence / "evidence-report.txt").exists())

    def test_large_and_unreadable_logs_are_bounded_without_hiding_diagnostics(self):
        log = self.evidence / "xcodebuild-weather-ui.log"
        log.write_bytes(b"old output\n" * 10000 + b"\xfflast compiler diagnostic\n")
        report, complete = REPORT.build_report(self.evidence)
        self.assertFalse(complete)
        self.assertIn("last compiler diagnostic", report)
        self.assertIn("Only the final bounded log tail is shown", report)
        self.assertLess(len(report), REPORT.LOG_TAIL_LIMIT + 2000)
        log.unlink()
        log.mkdir()
        report, _ = REPORT.build_report(self.evidence)
        self.assertIn("Log unavailable: IsADirectoryError", report)


if __name__ == "__main__":
    unittest.main()
