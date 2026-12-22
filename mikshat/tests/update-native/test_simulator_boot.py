import contextlib
import io
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

import simulator_boot


FIRST = "00000000-0000-4000-8000-000000000001"
SECOND = "00000000-0000-4000-8000-000000000002"
FOREIGN = "00000000-0000-4000-8000-000000000099"


class SimulatorCommands:
    def __init__(self, boot_results=(0,), *, create_results=None, fail_cleanup=False, fail_diagnostics=False,
                 create_warning=None):
        self.boot_results = list(boot_results)
        self.create_results = list(create_results or (FIRST, SECOND))
        self.fail_cleanup = fail_cleanup
        self.fail_diagnostics = fail_diagnostics
        self.create_warning = create_warning
        self.calls = []

    def __call__(self, arguments, *, stdout, stderr, text, timeout, check):
        self.calls.append((arguments, timeout))
        if arguments[:3] == ["xcrun", "simctl", "create"]:
            if self.create_warning:
                stderr.write(self.create_warning + "\n")
            result = self.create_results.pop(0)
            if isinstance(result, Exception):
                raise result
            stdout.write(result + "\n")
        elif arguments[:3] == ["xcrun", "simctl", "bootstatus"]:
            stdout.write("Waiting on Data Migration\nRunning plugin CoreSimulator migrator\n")
            result = self.boot_results.pop(0)
            if result == "timeout":
                stdout.flush()
                raise subprocess.TimeoutExpired(arguments, timeout)
            return SimpleNamespace(returncode=result)
        elif arguments[:3] in (["xcrun", "simctl", "shutdown"], ["xcrun", "simctl", "delete"]):
            if self.fail_cleanup:
                raise subprocess.TimeoutExpired(arguments, timeout)
        elif arguments[:3] == ["xcrun", "simctl", "list"] or arguments[0] == "log":
            if self.fail_diagnostics:
                raise subprocess.TimeoutExpired(arguments, timeout)
            stdout.write(json.dumps({"devices": {"runtime": [{"udid": FOREIGN, "state": "Booted"}]}}))
        return SimpleNamespace(returncode=0)


class SimulatorBootTests(unittest.TestCase):
    def run_helper(self, fake, directory, **options):
        with mock.patch.object(simulator_boot, "run_owned_command", side_effect=fake), contextlib.redirect_stdout(io.StringIO()):
            return simulator_boot.create_booted_simulator("Fixture", "device-type", "runtime", directory, **options)

    def report(self, directory):
        return json.loads((Path(directory) / "simulator-boot.json").read_text())

    def test_initial_success_does_not_retry_or_delete_the_returned_device(self):
        with tempfile.TemporaryDirectory() as directory:
            fake = SimulatorCommands()
            self.assertEqual(self.run_helper(fake, directory), FIRST)
            report = self.report(directory)
            self.assertTrue(report["passed"])
            self.assertFalse(report["recovered"])
            self.assertEqual(report["udid"], FIRST)
            self.assertEqual(len(report["attempts"]), 1)
            self.assertEqual([timeout for args, timeout in fake.calls if args[2] == "bootstatus"], [300])
            self.assertFalse(any(args[2] in {"shutdown", "delete"} for args, _ in fake.calls))

    def test_timeout_keeps_progress_and_retries_once_with_a_different_device(self):
        with tempfile.TemporaryDirectory() as directory:
            fake = SimulatorCommands(("timeout", 0))
            self.assertEqual(self.run_helper(fake, directory), SECOND)
            report = self.report(directory)
            self.assertTrue(report["passed"])
            self.assertTrue(report["recovered"])
            self.assertEqual([attempt["udid"] for attempt in report["attempts"]], [FIRST, SECOND])
            self.assertEqual([args[-1] for args, _ in fake.calls if args[:3] == ["xcrun", "simctl", "delete"]], [FIRST])
            first_log = Path(directory) / "attempt-1-bootstatus.log"
            self.assertIn("Waiting on Data Migration", first_log.read_text())
            self.assertTrue(next(row for row in report["commands"] if row["stage"] == "attempt-1-bootstatus")["timedOut"])
            self.assertTrue((Path(directory) / "attempt-1-diagnostic-devices.log").exists())
            self.assertTrue((Path(directory) / "attempt-2-bootstatus.log").exists())

    def test_create_stdout_uuid_is_not_contaminated_by_a_stderr_warning(self):
        with tempfile.TemporaryDirectory() as directory:
            fake = SimulatorCommands(create_warning="CoreSimulator: optional service warning")
            self.assertEqual(self.run_helper(fake, directory), FIRST)
            report = self.report(directory)
            self.assertEqual(len(report["attempts"]), 1)
            create = next(row for row in report["commands"] if row["stage"] == "attempt-1-create")
            self.assertEqual((Path(directory) / create["stdoutLog"]).read_text().strip(), FIRST)
            self.assertIn("optional service warning", (Path(directory) / create["log"]).read_text())
            self.assertEqual(create["timeoutSeconds"], 60)

    def test_two_failures_fail_closed_and_clean_both_devices(self):
        with tempfile.TemporaryDirectory() as directory:
            fake = SimulatorCommands(("timeout", "timeout"))
            with self.assertRaisesRegex(simulator_boot.SimulatorBootError, "after 2 bounded attempts"):
                self.run_helper(fake, directory)
            report = self.report(directory)
            self.assertFalse(report["passed"])
            self.assertNotIn("udid", report)
            self.assertEqual(len(report["attempts"]), 2)
            self.assertEqual([args[-1] for args, _ in fake.calls if args[:3] == ["xcrun", "simctl", "delete"]], [FIRST, SECOND])
            self.assertEqual(sum(args[:3] == ["xcrun", "simctl", "create"] for args, _ in fake.calls), 2)
            self.assertTrue(all(row["elapsedSeconds"] >= 0 for row in report["commands"]))

    def test_nonzero_bootstatus_is_failure_and_requires_the_recovery_to_pass(self):
        with tempfile.TemporaryDirectory() as directory:
            fake = SimulatorCommands((1, 0))
            self.assertEqual(self.run_helper(fake, directory), SECOND)
            report = self.report(directory)
            self.assertFalse(report["attempts"][0]["passed"])
            self.assertTrue(report["attempts"][1]["passed"])

    def test_create_failure_does_not_cleanup_an_unknown_identifier(self):
        with tempfile.TemporaryDirectory() as directory:
            fake = SimulatorCommands(create_results=(OSError("simctl unavailable"), SECOND))
            self.assertEqual(self.run_helper(fake, directory), SECOND)
            self.assertFalse(any(args[:3] in (["xcrun", "simctl", "shutdown"], ["xcrun", "simctl", "delete"])
                                 for args, _ in fake.calls))
            self.assertIn("simctl unavailable", self.report(directory)["attempts"][0]["error"])

    def test_malformed_create_output_never_reaches_boot_or_cleanup(self):
        with tempfile.TemporaryDirectory() as directory:
            fake = SimulatorCommands(create_results=("all", "not-a-device"))
            with self.assertRaises(simulator_boot.SimulatorBootError):
                self.run_helper(fake, directory)
            self.assertFalse(any(args[:2] == ["xcrun", "simctl"] and args[2] in {"boot", "bootstatus", "shutdown", "delete"}
                                 for args, _ in fake.calls))
            self.assertFalse(self.report(directory)["passed"])

    def test_failed_diagnostics_do_not_mask_original_failure_or_stop_cleanup(self):
        with tempfile.TemporaryDirectory() as directory:
            fake = SimulatorCommands(("timeout", 0), fail_diagnostics=True)
            self.assertEqual(self.run_helper(fake, directory), SECOND)
            report = self.report(directory)
            self.assertIn("bootstatus", report["attempts"][0]["error"])
            self.assertTrue(any(args[:3] == ["xcrun", "simctl", "delete"] for args, _ in fake.calls))
            rows = [row for row in report["commands"] if "diagnostic" in row["stage"]]
            self.assertEqual(len(rows), 3)
            self.assertTrue(all(row["timedOut"] for row in rows))

    def test_failed_cleanup_is_bounded_and_preserved_before_final_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            fake = SimulatorCommands(("timeout", "timeout"), fail_cleanup=True)
            with self.assertRaises(simulator_boot.SimulatorBootError):
                self.run_helper(fake, directory)
            report = self.report(directory)
            rows = [row for row in report["commands"] if row["stage"].endswith(("shutdown", "delete"))]
            self.assertEqual(len(rows), 4)
            self.assertTrue(all(row["timedOut"] and row["timeoutSeconds"] == 20 for row in rows))
            self.assertEqual(len(report["attempts"]), 2)

    def test_only_owned_devices_are_cleaned_and_shared_services_are_never_reset(self):
        with tempfile.TemporaryDirectory() as directory:
            fake = SimulatorCommands(("timeout", 0))
            self.run_helper(fake, directory)
            for arguments, _ in fake.calls:
                self.assertNotIn("all", arguments)
                self.assertNotIn(FOREIGN, arguments)
                self.assertNotIn(arguments[0], {"killall", "pkill", "launchctl"})
                if arguments[:3] in (["xcrun", "simctl", "shutdown"], ["xcrun", "simctl", "delete"]):
                    self.assertEqual(arguments[-1], FIRST)

    def test_shorter_bounded_timeout_is_supported_but_unbounded_values_are_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            fake = SimulatorCommands()
            self.assertEqual(self.run_helper(fake, directory, boot_timeout=15), FIRST)
            self.assertIn((["xcrun", "simctl", "bootstatus", FIRST, "-b"], 15), fake.calls)
        for timeout in (0, -1, 301, True, "300", float("nan"), float("inf")):
            with self.subTest(timeout=timeout), tempfile.TemporaryDirectory() as directory:
                fake = SimulatorCommands()
                with self.assertRaises(ValueError):
                    self.run_helper(fake, directory, boot_timeout=timeout)
                self.assertEqual(fake.calls, [])

    def test_optional_total_budget_reserves_cleanup_without_spawning_after_expiry(self):
        clock = [0.0]
        fake = SimulatorCommands(("timeout",))

        def timed(arguments, **options):
            if arguments[:3] == ["xcrun", "simctl", "bootstatus"] or arguments[2] in {"shutdown", "delete"}:
                clock[0] += options["timeout"]
            return fake(arguments, **options)

        with tempfile.TemporaryDirectory() as directory, \
                mock.patch.object(simulator_boot.time, "monotonic", side_effect=lambda: clock[0]):
            with self.assertRaises(simulator_boot.SimulatorBootError):
                self.run_helper(timed, directory, total_timeout=100)
            report = self.report(directory)
            self.assertFalse(report["passed"])
            self.assertEqual(report["totalTimeoutSeconds"], 100)
            self.assertEqual(clock[0], 100)
            self.assertEqual(sum(args[:3] == ["xcrun", "simctl", "create"] for args, _ in fake.calls), 1)
            self.assertEqual([args[-1] for args, _ in fake.calls if args[2] == "delete"], [FIRST])
            self.assertTrue(any(row.get("budgetExhausted") and row.get("commandStarted") is False
                                for row in report["commands"]))

    def test_optional_total_budget_does_not_remove_a_successful_second_attempt(self):
        with tempfile.TemporaryDirectory() as directory:
            fake = SimulatorCommands((1, 0))
            self.assertEqual(self.run_helper(fake, directory, total_timeout=240), SECOND)
            self.assertEqual(len(self.report(directory)["attempts"]), 2)
            self.assertTrue(self.report(directory)["recovered"])

    def test_weather_budget_runs_first_diagnostics_and_cleanup_then_a_full_recovery(self):
        clock = [0.0]
        fake = SimulatorCommands(("timeout", 0))

        def timed(arguments, **options):
            # Exercise the slowest allowed duration of every command, rather
            # than granting a second attempt only because fixtures are instant.
            clock[0] += options["timeout"]
            return fake(arguments, **options)

        with tempfile.TemporaryDirectory() as directory, \
                mock.patch.object(simulator_boot.time, "monotonic", side_effect=lambda: clock[0]):
            self.assertEqual(self.run_helper(timed, directory, boot_timeout=120, total_timeout=360,
                                             command_timeout=15, diagnostic_timeout=5, cleanup_timeout=10), SECOND)
            report = self.report(directory)
            self.assertTrue(report["passed"])
            self.assertTrue(report["recovered"])
            self.assertEqual(report["attemptsExecuted"], 2)
            self.assertEqual(clock[0], 335)
            rows = {row["stage"]: row for row in report["commands"]}
            self.assertEqual([rows[f"attempt-{number}-bootstatus"]["timeoutSeconds"]
                              for number in (1, 2)], [120, 120])
            self.assertEqual([rows[f"attempt-2-{stage}"]["timeoutSeconds"]
                              for stage in ("create", "boot")], [15, 15])
            diagnostics = [row for row in report["commands"] if "diagnostic" in row["stage"]]
            self.assertEqual(len(diagnostics), 3)
            self.assertTrue(all(row["commandStarted"] and row["timeoutSeconds"] == 5 for row in diagnostics))
            self.assertEqual([args[-1] for args, _ in fake.calls if args[2] == "delete"], [FIRST])
            self.assertTrue(all(row["commandStarted"] for row in report["commands"]))

    def test_weather_double_failure_keeps_final_diagnostics_best_effort_and_owned_cleanup_bounded(self):
        clock = [0.0]
        fake = SimulatorCommands(("timeout", "timeout"), fail_cleanup=True, fail_diagnostics=True)

        def timed(arguments, **options):
            clock[0] += options["timeout"]
            return fake(arguments, **options)

        with tempfile.TemporaryDirectory() as directory, \
                mock.patch.object(simulator_boot.time, "monotonic", side_effect=lambda: clock[0]):
            with self.assertRaises(simulator_boot.SimulatorBootError):
                self.run_helper(timed, directory, boot_timeout=120, total_timeout=360,
                                command_timeout=15, diagnostic_timeout=5, cleanup_timeout=10)
            report = self.report(directory)
            self.assertFalse(report["passed"])
            self.assertEqual(report["attemptsExecuted"], 2)
            self.assertEqual(clock[0], 360)
            self.assertEqual([timeout for args, timeout in fake.calls if args[2] == "bootstatus"], [120, 120])
            final_diagnostics = [row for row in report["commands"]
                                 if row["stage"].startswith("attempt-2-diagnostic-")]
            self.assertEqual([row["commandStarted"] for row in final_diagnostics], [True, False, False])
            self.assertTrue(all(row["budgetExhausted"] for row in final_diagnostics[1:]))
            self.assertEqual([args[-1] for args, _ in fake.calls if args[2] == "delete"], [FIRST, SECOND])
            cleanup = [row for row in report["commands"] if row["stage"].endswith(("-shutdown", "-delete"))]
            self.assertEqual(len(cleanup), 4)
            self.assertTrue(all(row["commandStarted"] and row["timeoutSeconds"] == 10 for row in cleanup))

    def test_invalid_optional_command_limits_cannot_start_any_command(self):
        for option, maximum in (("command_timeout", 60), ("diagnostic_timeout", 15), ("cleanup_timeout", 20)):
            for value in (0, -1, maximum + 1, True, str(maximum), float("inf"), float("nan")):
                with self.subTest(option=option, value=value), tempfile.TemporaryDirectory() as directory:
                    fake = SimulatorCommands()
                    with self.assertRaises(ValueError):
                        self.run_helper(fake, directory, **{option: value})
                    self.assertEqual(fake.calls, [])

    def test_cancellation_keeps_partial_log_and_cleans_only_the_owned_device(self):
        fake = SimulatorCommands()

        def interrupted(arguments, **options):
            if arguments[:3] == ["xcrun", "simctl", "bootstatus"]:
                options["stdout"].write("Actual partial boot progress before interruption\n")
                raise KeyboardInterrupt("cancelled")
            return fake(arguments, **options)

        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaises(KeyboardInterrupt):
                self.run_helper(interrupted, directory, total_timeout=240)
            self.assertFalse(self.report(directory)["passed"])
            self.assertIn("partial boot progress", (Path(directory) / "attempt-1-bootstatus.log").read_text())
            self.assertEqual([args[-1] for args, _ in fake.calls if args[2] == "delete"], [FIRST])

    def test_invalid_optional_total_budget_cannot_start_any_command(self):
        for value in (0, 40, 901, True, "240", float("inf"), float("nan")):
            with self.subTest(value=value), tempfile.TemporaryDirectory() as directory:
                fake = SimulatorCommands()
                with self.assertRaises(ValueError):
                    self.run_helper(fake, directory, total_timeout=value)
                self.assertEqual(fake.calls, [])


@unittest.skipUnless(os.name == "posix", "Native startup runs on macOS")
class SimulatorOwnedProcessTests(unittest.TestCase):
    def test_real_startup_command_timeout_kills_its_descendant_group_and_retains_progress(self):
        child = None
        with tempfile.TemporaryDirectory() as directory:
            report = {"commands": []}
            commands = simulator_boot._Commands(Path(directory), report)
            descendant = "import signal,time; signal.signal(signal.SIGTERM,signal.SIG_IGN); time.sleep(30)"
            leader = ("import subprocess,sys,time; "
                      f"child=subprocess.Popen([sys.executable,'-c',{descendant!r}]); "
                      "print('owned-child',child.pid,flush=True); time.sleep(30)")
            try:
                with self.assertRaises(subprocess.TimeoutExpired):
                    commands.run("owned-startup", [sys.executable, "-u", "-c", leader], 0.3)
                text = (Path(directory) / "owned-startup.log").read_text()
                self.assertIn("owned-child", text)
                child = int(text.split("owned-child ")[1].split()[0])
                status = subprocess.run(["ps", "-o", "stat=", "-p", str(child)], capture_output=True,
                                        text=True, timeout=2).stdout.strip()
                self.assertTrue(not status or status.startswith("Z"),
                                "The owned descendant must have exited; a container may retain its zombie briefly")
                self.assertTrue(report["commands"][0]["timedOut"])
            finally:
                if child is not None:
                    try:
                        os.kill(child, signal.SIGKILL)
                    except ProcessLookupError:
                        pass


if __name__ == "__main__":
    unittest.main()
