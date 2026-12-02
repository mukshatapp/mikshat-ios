from contextlib import ExitStack, redirect_stdout
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch


sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "update-native"))
import vehicle_routing


class VehicleRoutingRunnerTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        linked_parent = root / "linked-parent"
        linked_parent.symlink_to(root, target_is_directory=True)
        self.output = linked_parent / "verification"
        self.sim_calls = []

    def simctl(self, *arguments, **kwargs):
        self.sim_calls.append(arguments)
        text = ""
        if arguments[0] == "list":
            text = json.dumps({"runtimes": [{"isAvailable": True, "version": "27.0",
                                            "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-0"}]})
        elif arguments[0] == "create":
            text = "isolated-simulator"
        return subprocess.CompletedProcess(arguments, 0, stdout=text)

    def run_gate(self, status=0, *, timeout=False, verify_error=None, boot_error=None):
        calls = []

        def run(arguments, **kwargs):
            calls.append((arguments, kwargs))
            if timeout:
                raise subprocess.TimeoutExpired(arguments, 480)
            return subprocess.CompletedProcess(arguments, status)

        def verify(options):
            if options.test_outcome != "success":
                raise RuntimeError("Actual Metal native evidence failed")
            if verify_error:
                raise verify_error

        monitor = Mock()
        monitor.poll.return_value = 0
        with ExitStack() as stack:
            stack.enter_context(redirect_stdout(io.StringIO()))
            stack.enter_context(patch.object(sys, "argv", ["vehicle_routing.py", "--products", "build/Products",
                                                          "--output-dir", str(self.output)]))
            stack.enter_context(patch.object(vehicle_routing.renderer, "simctl", side_effect=self.simctl))
            self.boot = stack.enter_context(patch.object(vehicle_routing, "create_booted_simulator",
                                                         return_value="isolated-simulator", side_effect=boot_error))
            prepare = stack.enter_context(patch.object(vehicle_routing.renderer, "prepare"))
            verified = stack.enter_context(patch.object(vehicle_routing.renderer, "verify", side_effect=verify))
            stack.enter_context(patch.object(vehicle_routing, "command"))
            stack.enter_context(patch.object(vehicle_routing.subprocess, "Popen", return_value=monitor))
            stack.enter_context(patch.object(vehicle_routing.subprocess, "run", side_effect=run))
            if status or timeout or verify_error or boot_error:
                with self.assertRaisesRegex(RuntimeError, "evidence"):
                    vehicle_routing.main()
            else:
                vehicle_routing.main()
        return calls, prepare, verified

    def test_all_three_active_metal_cases_still_reach_strict_evidence_verification(self):
        calls, prepare, verified = self.run_gate()
        self.assertEqual(prepare.call_count, 1)
        self.assertEqual(verified.call_count, 1)
        self.assertEqual(verified.call_args.args[0].test_outcome, "success")
        self.assertEqual(self.boot.call_count, 1)
        self.assertEqual(self.boot.call_args.args[-1], self.output.resolve() / "simulator-boot")
        arguments, options = calls[0]
        required = {f"-only-testing:OMapsTests/{name}/{method}"
                    for name, methods in vehicle_routing.renderer.CASES.items() for method in methods}
        self.assertEqual(len(required), 3)
        self.assertEqual({value for value in arguments if value.startswith("-only-testing:")}, required)
        self.assertEqual(arguments[arguments.index("-collect-test-diagnostics") + 1], "never")
        self.assertEqual(options["timeout"], 480)
        report = json.loads((self.output / "timings.json").read_text())
        self.assertEqual([phase["phase"] for phase in report["phases"]], [
            "create-simulator", "boot-simulator", "install-app-and-map-fixtures",
            "run-active-metal-tests", "verify-native-evidence", "cleanup"])
        self.assertGreaterEqual(report["elapsedSeconds"], 0)

    def test_test_failure_still_fails_and_emits_phase_times_and_cleanup(self):
        _, _, verified = self.run_gate(status=65)
        self.assertEqual(verified.call_args.args[0].test_outcome, "failure")
        self.assertTrue((self.output / "timings.json").is_file())
        self.assertIn(("shutdown", "isolated-simulator"), self.sim_calls)
        self.assertIn(("delete", "isolated-simulator"), self.sim_calls)

    def test_timeout_remains_a_failed_evidence_result(self):
        _, _, verified = self.run_gate(timeout=True)
        self.assertEqual(verified.call_args.args[0].test_outcome, "failure")
        self.assertIn("bounded 480-second timeout", (self.output / "xcodebuild-renderer.log").read_text())
        self.assertTrue((self.output / "timings.json").is_file())

    def test_successful_test_process_cannot_override_missing_native_evidence(self):
        _, _, verified = self.run_gate(verify_error=RuntimeError("Required native evidence missing"))
        self.assertEqual(verified.call_args.args[0].test_outcome, "success")
        self.assertTrue((self.output / "timings.json").is_file())

    def test_exhausted_simulator_recovery_never_installs_or_runs_native_tests(self):
        calls, prepare, verified = self.run_gate(boot_error=RuntimeError("Simulator boot evidence failed"))
        self.assertEqual(calls, [])
        prepare.assert_not_called()
        verified.assert_not_called()
        self.assertFalse(any(call[0] in {"shutdown", "delete"} for call in self.sim_calls),
                         "The boot helper already owns cleanup of unsuccessful attempts")
        report = json.loads((self.output / "timings.json").read_text())
        self.assertEqual([phase["phase"] for phase in report["phases"]], [
            "create-simulator", "boot-simulator", "cleanup"])


if __name__ == "__main__":
    unittest.main()
