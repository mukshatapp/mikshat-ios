import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location("time_step", ROOT / "mikshat/ci/time_step.py")
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class TimingTests(unittest.TestCase):
    def test_success_and_failure_are_both_recorded_without_command_arguments(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "steps.jsonl"
            for code in (0, 7):
                actual = MODULE.main(["--name", "verification", "--output", str(output), "--",
                                      sys.executable, "-c", f"raise SystemExit({code})", "private-argument"])
                self.assertEqual(actual, code)
            results = [json.loads(line) for line in output.read_text().splitlines()]
            self.assertEqual([item["exitCode"] for item in results], [0, 7])
            self.assertTrue(all(item["seconds"] >= 0 for item in results))
            self.assertNotIn("private-argument", output.read_text())

    def test_missing_command_is_recorded_as_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "steps.jsonl"
            code = MODULE.main(["--name", "missing", "--output", str(output), "--",
                                str(Path(directory) / "no-command")])
            self.assertEqual(code, 127)
            self.assertEqual(json.loads(output.read_text())["exitCode"], 127)


if __name__ == "__main__":
    unittest.main()
