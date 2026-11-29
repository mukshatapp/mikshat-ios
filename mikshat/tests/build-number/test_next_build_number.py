import importlib.util
import io
from pathlib import Path
import subprocess
import unittest
from contextlib import redirect_stderr, redirect_stdout
from unittest.mock import call, patch


SOURCE = Path(__file__).resolve().parents[2] / "next_build_number.py"
SPEC = importlib.util.spec_from_file_location("next_build_number", SOURCE)
builds = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(builds)


class NextBuildNumberTests(unittest.TestCase):
    app_id = "6828427541"
    version = "4.6.23"
    previous = "4.6.22"

    def result(self, output, code=0, stderr=""):
        return subprocess.CompletedProcess([], code, stdout=output, stderr=stderr)

    def choose(self, outputs, project="12"):
        with patch.object(builds.subprocess, "run", side_effect=[self.result(value) for value in outputs]) as run:
            value = builds.next_build_number(self.app_id, self.version, self.previous, project)
        return value, run

    def test_older_release_can_have_higher_build_than_new_train(self):
        value, _ = self.choose(["7\n", "6\n", "42\n", "39\n"])
        self.assertEqual(value, 43)

    def test_each_apple_source_can_supply_the_highest_build(self):
        for highest in range(4):
            with self.subTest(highest=highest):
                outputs = ["5"] * 4
                outputs[highest] = "91"
                value, _ = self.choose(outputs)
                self.assertEqual(value, 92)

    def test_project_counter_is_a_floor_and_never_decremented(self):
        value, _ = self.choose(["8", "7", "9", "10"], project="200")
        self.assertEqual(value, 200)

    def test_minimum_candidate_is_four(self):
        value, _ = self.choose(["0", "0", "0", "0"], project="1")
        self.assertEqual(value, 4)

    def test_exact_existing_cli_commands_query_both_ios_trains(self):
        _, run = self.choose(["1", "1", "2", "2"])
        expected = []
        for train in (self.version, self.previous):
            for command, flag, _ in builds.QUERIES:
                expected.append(call(["app-store-connect", command, self.app_id, flag, train, "--platform", "IOS"],
                                     capture_output=True, text=True, check=False, timeout=120))
        self.assertEqual(run.call_args_list, expected)

    def test_successful_explicit_absent_new_train_is_not_an_error_fallback(self):
        absent = self.result("", stderr=f"\x1b[33mDid not find latest build for app {self.app_id}\x1b[0m\n")
        with patch.object(builds.subprocess, "run", side_effect=[absent, absent, self.result("42"), self.result("39")]):
            value = builds.next_build_number(self.app_id, self.version, self.previous, "12")
        self.assertEqual(value, 43)

    def test_empty_output_without_explicit_absence_is_rejected(self):
        for output in ("", "  \n"):
            with self.subTest(output=output), patch.object(builds.subprocess, "run", return_value=self.result(output)):
                with self.assertRaises(builds.BuildNumberError):
                    builds.next_build_number(self.app_id, self.version, self.previous, "12")

    def test_absence_for_another_app_does_not_confirm_missing_build(self):
        with patch.object(builds.subprocess, "run", return_value=self.result(
                "", stderr="Did not find latest build for app 99999")):
            with self.assertRaises(builds.BuildNumberError):
                builds.next_build_number(self.app_id, self.version, self.previous, "12")

    def test_missing_or_invalid_numeric_results_are_rejected(self):
        for value in (None, "None", "null", "-1", "1.2", "NaN", "1\n2", "build 7", "١٢"):
            with self.subTest(value=value), patch.object(builds.subprocess, "run", return_value=self.result(value)):
                with self.assertRaises(builds.BuildNumberError):
                    builds.next_build_number(self.app_id, self.version, self.previous, "12")

    def test_nonzero_query_fails_even_with_numeric_or_absent_output(self):
        for value in ("42", ""):
            with self.subTest(value=value), patch.object(builds.subprocess, "run", return_value=self.result(
                    value, code=1, stderr=f"Did not find latest build for app {self.app_id}")) as run:
                with self.assertRaises(builds.BuildNumberError):
                    builds.next_build_number(self.app_id, self.version, self.previous, "12")
                self.assertEqual(run.call_count, 1)

    def test_later_failure_cannot_select_from_partial_success(self):
        for failed_query in range(4):
            with self.subTest(failed_query=failed_query):
                results = [self.result("42")] * 4
                results[failed_query] = self.result("", code=1, stderr="authentication or network failure")
                with patch.object(builds.subprocess, "run", side_effect=results):
                    with self.assertRaises(builds.BuildNumberError):
                        builds.next_build_number(self.app_id, self.version, self.previous, "12")

    def test_timeout_and_missing_executable_fail_closed(self):
        for error in (FileNotFoundError("secret detail"), subprocess.TimeoutExpired(["secret"], 120)):
            with self.subTest(error=type(error).__name__), patch.object(builds.subprocess, "run", side_effect=error):
                with self.assertRaises(builds.BuildNumberError) as caught:
                    builds.next_build_number(self.app_id, self.version, self.previous, "12")
                self.assertNotIn("secret", str(caught.exception))

    def test_invalid_project_counter_is_rejected_before_apple_queries(self):
        for value in ("0", "-1", "", "abc", "1.0", None):
            with self.subTest(value=value), patch.object(builds.subprocess, "run") as run:
                with self.assertRaises(builds.BuildNumberError):
                    builds.next_build_number(self.app_id, self.version, self.previous, value)
                run.assert_not_called()

    def test_invalid_app_or_marketing_versions_are_rejected_before_queries(self):
        inputs = [("bad", self.version, self.previous), (self.app_id, "-4.6", self.previous),
                  (self.app_id, self.version, "bad"), (self.app_id, self.version, self.version)]
        for app_id, version, previous in inputs:
            with self.subTest(app_id=app_id, version=version, previous=previous), patch.object(builds.subprocess, "run") as run:
                with self.assertRaises(builds.BuildNumberError):
                    builds.next_build_number(app_id, version, previous, "12")
                run.assert_not_called()

    def test_cli_success_prints_only_integer(self):
        out, err = io.StringIO(), io.StringIO()
        with patch.object(builds.subprocess, "run", return_value=self.result("42")), redirect_stdout(out), redirect_stderr(err):
            status = builds.main(["--app-id", self.app_id, "--version", self.version,
                                  "--previous-version", self.previous, "--project-build-number", "12"])
        self.assertEqual(status, 0)
        self.assertEqual(out.getvalue(), "43\n")
        self.assertEqual(err.getvalue(), "")

    def test_cli_failure_never_echoes_captured_secret_diagnostics(self):
        out, err = io.StringIO(), io.StringIO()
        result = self.result("private-key-secret", code=1, stderr="token=secret")
        with patch.object(builds.subprocess, "run", return_value=result), redirect_stdout(out), redirect_stderr(err):
            status = builds.main(["--app-id", self.app_id, "--version", self.version,
                                  "--previous-version", self.previous, "--project-build-number", "12"])
        self.assertEqual(status, 1)
        self.assertEqual(out.getvalue(), "")
        self.assertNotIn("secret", err.getvalue())
        self.assertIn("selection failed", err.getvalue())


if __name__ == "__main__":
    unittest.main()
