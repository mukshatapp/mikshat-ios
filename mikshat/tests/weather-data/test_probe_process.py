import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

from probe_process import ProbeDeadlineError, ProbeStages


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


if __name__ == "__main__":
    unittest.main()
