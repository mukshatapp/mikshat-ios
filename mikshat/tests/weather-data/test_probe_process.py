import json
import importlib.util
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest import mock

from probe_process import ProbeDeadlineError, ProbeStages

BOOT_SPEC = importlib.util.spec_from_file_location("probe_group_boot_helper",
    Path(__file__).resolve().parents[1] / "update-native/simulator_boot.py")
BOOT = importlib.util.module_from_spec(BOOT_SPEC)
BOOT_SPEC.loader.exec_module(BOOT)


@unittest.skipUnless(os.name == "posix", "The native preflight runs on macOS")
class ProbeProcessTests(unittest.TestCase):
    def records(self, directory):
        return [json.loads(line) for line in (Path(directory) / "phases.jsonl").read_text().splitlines()]

    def test_captured_json_stdout_stays_separate_from_stderr_and_is_journaled(self):
        with tempfile.TemporaryDirectory() as directory:
            stages = ProbeStages(directory)
            text = stages.output("json", [sys.executable, "-u", "-c",
                'import json,sys; print(json.dumps({"realCommand":True})); print("diagnostic warning",file=sys.stderr)'])
            self.assertEqual(json.loads(text), {"realCommand": True})
            self.assertIn("diagnostic warning", (Path(directory) / "json.stderr.log").read_text())
            self.assertEqual([row["event"] for row in self.records(directory)], ["command-start", "command-finished"])

    def test_nonzero_exit_is_a_failure_with_its_real_error_log(self):
        with tempfile.TemporaryDirectory() as directory:
            stages = ProbeStages(directory)
            with self.assertRaises(subprocess.CalledProcessError) as caught:
                stages.run("failure", [sys.executable, "-u", "-c", 'import sys; print("explicit child failure"); sys.exit(7)'], 5)
            self.assertEqual(caught.exception.returncode, 7)
            self.assertIn("explicit child failure", (Path(directory) / "failure.log").read_text())
            self.assertEqual(self.records(directory)[-1]["exitStatus"], 7)

    def test_exhausted_total_deadline_does_not_spawn_another_command(self):
        with tempfile.TemporaryDirectory() as directory:
            stages = ProbeStages(directory)
            with mock.patch("probe_process.time.monotonic", return_value=stages.deadline + 1), \
                    mock.patch("probe_process.subprocess.Popen") as spawn:
                with self.assertRaises(ProbeDeadlineError):
                    stages.run("too-late", ["must-not-run"], 5)
            spawn.assert_not_called()
            self.assertEqual(self.records(directory)[-1]["event"], "deadline-exhausted")

    def test_timeout_preserves_partial_output_and_leaves_an_unrelated_process_alive(self):
        foreign = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)"], start_new_session=True)
        try:
            with tempfile.TemporaryDirectory() as directory:
                stages = ProbeStages(directory, progress_seconds=0.05)
                with self.assertRaises(subprocess.TimeoutExpired):
                    stages.run("slow", [sys.executable, "-u", "-c", 'import time; print("before timeout"); time.sleep(30)'], 0.2)
                self.assertIn("before timeout", (Path(directory) / "slow.log").read_text())
                rows = self.records(directory)
                self.assertTrue(any(row["event"] == "command-progress" for row in rows))
                self.assertEqual(rows[-1]["reason"], "TimeoutExpired")
                self.assertIsNone(foreign.poll(), "Only the command's newly created process group may be terminated")
                with self.assertRaises(ProcessLookupError):
                    os.kill(rows[-1]["pid"], 0)
        finally:
            foreign.terminate()
            foreign.wait(timeout=5)

    def test_cancellation_preserves_output_and_restores_the_original_signal_handler(self):
        previous = signal.getsignal(signal.SIGINT)
        with tempfile.TemporaryDirectory() as directory:
            stages = ProbeStages(directory)
            stages.install_signal_handlers()
            try:
                with self.assertRaises(KeyboardInterrupt):
                    stages.run("cancelled", [sys.executable, "-u", "-c",
                        'import os,signal,time; print("before cancellation"); time.sleep(.1); '
                        'os.kill(os.getppid(),signal.SIGINT); time.sleep(30)'], 5)
            finally:
                stages.close()
            self.assertIn("before cancellation", (Path(directory) / "cancelled.log").read_text())
            self.assertEqual(self.records(directory)[-1]["reason"], "KeyboardInterrupt")
            self.assertEqual(signal.getsignal(signal.SIGINT), previous)

    def test_slow_progress_tail_cannot_write_after_the_terminal_event_or_bounded_join(self):
        for outcome in ("finished", "timeout", "cancelled"):
            with self.subTest(outcome=outcome), tempfile.TemporaryDirectory() as directory:
                stages = ProbeStages(directory, progress_seconds=0.001)
                tail_started = threading.Event()
                release_tail = threading.Event()
                progress_threads = []
                caller = threading.current_thread()

                def slow_tail(_path):
                    if threading.current_thread() is not caller:
                        progress_threads.append(threading.current_thread())
                        tail_started.set()
                        if not release_tail.wait(timeout=5):
                            raise AssertionError("The test must release its blocked heartbeat")
                    return "controlled command output"

                def completed_command(*, timeout):
                    self.assertTrue(tail_started.wait(timeout=2), "The heartbeat must enter tail before completion")
                    if outcome == "timeout":
                        raise subprocess.TimeoutExpired(["fixture-command"], timeout)
                    if outcome == "cancelled":
                        raise KeyboardInterrupt("fixture cancellation")
                    return 0

                process = mock.Mock(pid=12345)
                process.wait.side_effect = completed_command
                try:
                    with mock.patch("probe_process.subprocess.Popen", return_value=process), \
                            mock.patch.object(stages, "tail", side_effect=slow_tail), \
                            mock.patch.object(stages, "terminate_owned_group"):
                        if outcome == "finished":
                            stages.run("fixture", ["fixture-command"], 5)
                        else:
                            error = subprocess.TimeoutExpired if outcome == "timeout" else KeyboardInterrupt
                            with self.assertRaises(error):
                                stages.run("fixture", ["fixture-command"], 5)
                        # run() has already returned from its bounded one-second
                        # join while the heartbeat is still blocked in tail().
                        self.assertEqual(len(progress_threads), 1)
                        self.assertTrue(progress_threads[0].is_alive())
                        before_release = self.records(directory)
                        terminal = "command-finished" if outcome == "finished" else "command-interrupted"
                        self.assertEqual(before_release[-1]["event"], terminal)
                        release_tail.set()
                        progress_threads[0].join(timeout=2)
                        self.assertFalse(progress_threads[0].is_alive())
                        self.assertEqual(self.records(directory), before_release,
                                         "A late heartbeat must not follow the terminal journal event")
                finally:
                    release_tail.set()
                    for thread in progress_threads:
                        thread.join(timeout=2)


class DarwinProcessGroupTests(unittest.TestCase):
    helpers = (ProbeStages.terminate_owned_group, BOOT._terminate_owned_group)

    def test_exited_leader_and_then_missing_group_accepts_darwin_zombie_eperm(self):
        for helper in self.helpers:
            with self.subTest(helper=helper.__qualname__):
                process = mock.Mock(pid=12345)
                process.poll.return_value = -signal.SIGTERM
                with mock.patch("os.killpg", side_effect=[None, PermissionError(1, "EPERM"),
                                                          ProcessLookupError()]) as send, \
                        mock.patch("time.sleep"):
                    helper(process)
                self.assertEqual(send.call_args_list, [mock.call(12345, signal.SIGTERM),
                    mock.call(12345, signal.SIGKILL), mock.call(12345, 0)])
                process.poll.assert_called_once_with()

    def test_live_leader_never_suppresses_permission_error_or_sends_signal_zero(self):
        for helper in self.helpers:
            with self.subTest(helper=helper.__qualname__):
                process = mock.Mock(pid=12345)
                process.poll.return_value = None
                with mock.patch("os.killpg", side_effect=[None, PermissionError(1, "EPERM")]) as send, \
                        mock.patch("time.sleep"):
                    with self.assertRaises(PermissionError):
                        helper(process)
                self.assertEqual(send.call_count, 2)
                process.wait.assert_not_called()

    def test_existing_or_unverifiable_group_never_suppresses_permission_error(self):
        for helper in self.helpers:
            for final in (None, PermissionError(1, "Cannot verify group")):
                with self.subTest(helper=helper.__qualname__, final=final):
                    process = mock.Mock(pid=12345)
                    process.poll.return_value = 0
                    with mock.patch("os.killpg", side_effect=[None, PermissionError(1, "EPERM"), final]), \
                            mock.patch("time.sleep"):
                        with self.assertRaises(PermissionError):
                            helper(process)
                    process.wait.assert_not_called()


if __name__ == "__main__":
    unittest.main()
