from contextlib import redirect_stdout
from copy import deepcopy
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch
from urllib.parse import quote, quote_plus

DIRECTORY = Path(__file__).resolve().parent
sys.path.insert(0, str(DIRECTORY))
SPEC = importlib.util.spec_from_file_location("live_google_runner", DIRECTORY / "run.py")
runner = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(runner)
HEAD = "a" * 40


def event(name, status, case=runner.CASE):
    return f"Test Case '-[Module.{name} {case}]' {status}."


def manifest():
    phases = []
    for index, (phase, image) in enumerate(zip(("before", "enabled", "disabled"), runner.IMAGES)):
        enabled = phase == "enabled"
        state = {"bundleIdentifier": runner.BUNDLE, "language": "ar", "testRendererDisabled": False,
                 "rendererReady": True, "metalLayer": True, "windowAttached": True,
                 "enabled": enabled, "tilesEnabled": enabled, "attributionCoversViewport": enabled,
                 "logoVisible": enabled, "copyrightPresent": enabled, "copyrightEmpty": False,
                 "viewport": [24.70, 46.66, 24.73, 46.69], "nativeZoom": 17}
        phases.append({"phase": phase, "file": image, "capturedAt": 100 + index, "state": state})
    return {"schemaVersion": 1, "sourceHead": HEAD, "case": runner.FULL_CASE, "completed": True,
            "language": "ar", "runtimeVersion": "27.0", "deviceModel": "iPhone", "phases": phases,
            "scope": runner.NATIVE_SCOPE}


class LiveRunnerTests(unittest.TestCase):
    def test_metal_recovery_evidence_excludes_raw_commands_and_streams(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "summary.json"
            self.assertEqual(runner.metal_preflight_evidence(path), {"reportAvailable": False})
            path.write_text(json.dumps({"passed": False, "downloadAttempts": 2,
                "functionalChecks": [{"stage": "afterDownload", "passed": False,
                                      "xcodeProjectChecked": True, "xcodeProjectPassed": False,
                                      "stdout": "private stream"}],
                "commands": [{"command": ["xcodebuild", "-downloadComponent", "private argument"],
                              "exitStatus": 70, "stdout": "private stream", "stderr": "private URL"},
                             {"command": ["xcodebuild", "build", "private argument"],
                              "exitStatus": None, "timedOut": True, "stdout": "private stream"}]}))
            result = runner.metal_preflight_evidence(path)
            self.assertEqual(result["downloadExitStatuses"], [70])
            self.assertEqual(result["downloadAttempts"], 2)
            self.assertFalse(result["passed"])
            self.assertTrue(result["checks"][0]["xcodeProjectChecked"])
            self.assertEqual(result["xcodeBuildOutcomes"], [{"exitStatus": None, "timedOut": True, "cancelled": False}])
            self.assertNotIn("private", json.dumps(result))
            path.write_text("invalid JSON")
            self.assertEqual(runner.metal_preflight_evidence(path), {"reportAvailable": False})

    def test_explicit_opt_in_and_dedicated_key_are_required_before_commands(self):
        for values in ({}, {"MIKSHAT_LIVE_GOOGLE_OPT_IN": "1", "GOOGLE_API_KEY": "fixture"}):
            with self.assertRaises(ValueError):
                runner.validate_environment(values)
        with tempfile.TemporaryDirectory() as directory, patch.dict(os.environ, {}, clear=True), \
                patch.object(runner, "source_identity") as source, redirect_stdout(io.StringIO()):
            self.assertEqual(runner.main(["--output-dir", directory]), 1)
            source.assert_not_called()
            self.assertFalse(json.loads((Path(directory) / "summary.json").read_text())["passed"])

    def test_plan_is_copied_and_requires_one_target(self):
        plan = {"targets": [{"BlueprintName": "MikshatSimulatorSetupUITests", "EnvironmentVariables": {"KEEP": "yes"}}]}
        original = deepcopy(plan)
        result = runner.patch_plan(plan, HEAD, "ar")
        self.assertEqual(plan, original)
        self.assertEqual(result["targets"][0]["EnvironmentVariables"]["MIKSHAT_LIVE_SOURCE_HEAD"], HEAD)
        for value in ({}, {"one": plan, "two": plan}):
            with self.assertRaises(ValueError):
                runner.patch_plan(value, HEAD, "ar")

    def test_commit_must_match_clean_checkout(self):
        with patch.object(runner, "read_output", side_effect=[HEAD.encode(), b""]):
            self.assertEqual(runner.source_identity({"CM_COMMIT": HEAD}), HEAD)
        with patch.object(runner, "read_output", return_value=HEAD.encode()), self.assertRaises(ValueError):
            runner.source_identity({"CM_COMMIT": "b" * 40})
        with patch.object(runner, "read_output", side_effect=[HEAD.encode(), b" M changed"]), self.assertRaises(ValueError):
            runner.source_identity({"CM_COMMIT": HEAD})

    def test_manifest_requires_release_metal_locale_camera_and_exact_schema(self):
        value = manifest()
        value["phases"][1]["state"]["copyrightEmpty"] = True
        runner.validate_manifest(value, HEAD, "ar")
        for field, replacement in (("bundleIdentifier", "com.mikshat.maps.debug"), ("nativeZoom", 18),
                                   ("rendererReady", False), ("testRendererDisabled", True), ("language", "en"),
                                   ("viewport", [24.70, 46.66, 24.7301, 46.69])):
            data = manifest()
            data["phases"][1]["state"][field] = replacement
            with self.subTest(field=field), self.assertRaises(ValueError):
                runner.validate_manifest(data, HEAD, "ar")
        for data in (dict(manifest(), completed=False), dict(manifest(), extra="not exported")):
            with self.assertRaises(ValueError):
                runner.validate_manifest(data, HEAD, "ar")

    def test_one_start_pass_and_successful_deep_link_are_required(self):
        for extra in (None, event(runner.CLASS, "started"), event(runner.CLASS, "skipped"),
                      event(runner.CLASS, "failed"), event("OtherClass", "passed"), runner.MARKER):
            commands = runner.Commands({"stages": []})
            for line in (event(runner.CLASS, "started"), runner.MARKER, event(runner.CLASS, "passed")):
                commands.record_line(line, lambda: True)
            if extra:
                commands.record_line(extra, lambda: True)
            self.assertEqual(commands.native_passed(), extra is None)

    def test_redacted_diagnostics_keep_no_raw_or_encoded_credentials(self):
        secret = "fixture/private+value?="
        for form in (secret, quote(secret, safe=""), quote_plus(secret, safe="")):
            result = runner.redact_diagnostic("file.swift: error: " + form + " https://example.test/?key=private session=opaque123 Bearer bearer123", {"MIKSHAT_GOOGLE_IOS_API_KEY": secret})
            for forbidden in (form, "https://", "opaque123", "bearer123"):
                self.assertNotIn(forbidden, result)
        self.assertIsNone(runner.redact_diagnostic("normal progress", {}))
        commands = runner.Commands({"stages": []})
        for index in range(25):
            commands.record_line("file.swift: error: " + str(index) + " " + "x" * 2000)
        self.assertEqual(len(commands.diagnostics), 20)
        self.assertTrue(all(len(value) <= 1024 for value in commands.diagnostics))

    def test_sandbox_diagnostics_keep_only_known_leaf_names_without_random_paths(self):
        prefix = "error: Sandbox: Python deny file-write-create /Users/builder/clone/build/private/"
        for name in ("MikshatServiceConfiguration.plist", "MikshatServiceConfiguration.tmp.plist",
                     "MikshatServiceConfiguration"):
            result = runner.redact_diagnostic(prefix + name, {})
            self.assertIn("[PATH]/" + name, result)
            self.assertNotIn("/Users/builder", result)
        result = runner.redact_diagnostic(prefix + ".mikshat-services-opaqueRandomSuffix", {})
        self.assertIn(".mikshat-services-[RANDOM]", result)
        self.assertNotIn("opaqueRandomSuffix", result)
        opaque = "q" * 24 + "/" + "x" * 24
        self.assertNotIn(opaque, runner.redact_diagnostic("file.swift: error: " + opaque, {}))

    def test_recovered_stage_diagnostics_do_not_lose_their_stage(self):
        commands = runner.Commands({"stages": []})
        with redirect_stdout(io.StringIO()):
            commands.run("metal-preflight", [sys.executable, "-c", "print('error: earlier probe failure')"], 5)
            commands.run("build-release-for-testing", [sys.executable, "-c", "print('error: current build failure')"], 5)
        self.assertTrue(commands.diagnostics[0].startswith("[metal-preflight]"))
        self.assertTrue(commands.diagnostics[1].startswith("[build-release-for-testing]"))

    def test_bounded_output_never_prints_raw_lines_and_rejects_oversized_native_lines(self):
        commands = runner.Commands({"stages": []})
        script = "print('fixture-private-raw');print(" + repr(event(runner.CLASS, "started")) + ");print(" + repr(runner.MARKER) + ");print(" + repr(event(runner.CLASS, "passed")) + ")"
        output = io.StringIO()
        with redirect_stdout(output):
            self.assertEqual(commands.run("fixture", [sys.executable, "-c", script], 5, on_map=lambda: True), 0)
            self.assertEqual(commands.run("fixture", [sys.executable, "-c", "print('x'*70000)"], 5, on_map=lambda: True, check=False), -1)
        self.assertNotIn("fixture-private-raw", output.getvalue())
        with self.assertRaises(ValueError):
            runner.read_output([sys.executable, "-c", "print('x'*1000)"], maximum=10)

    def test_exited_leader_cannot_leave_a_child_holding_output(self):
        script = "import subprocess,sys; child=subprocess.Popen([sys.executable,'-c','import time;time.sleep(20)']); print(child.pid,flush=True)"
        for fail_consumer in (False, True):
            holder = []
            def consume(data):
                holder.append(int(data.strip()))
                if fail_consumer:
                    time.sleep(0.1)
                    raise ValueError("controlled fixture failure")
            if fail_consumer:
                with self.assertRaises(ValueError):
                    runner._execute([sys.executable, "-c", script], 5, consume)
            else:
                self.assertTrue(runner._execute([sys.executable, "-c", script], 5, consume)[1])
            state = subprocess.run(["ps", "-p", str(holder[0]), "-o", "stat="], capture_output=True, text=True, timeout=2)
            self.assertTrue(state.returncode == 1 or state.stdout.strip().startswith("Z"), state.stdout)

    def test_stale_output_is_rejected_before_external_work(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(runner, "source_identity") as identity, redirect_stdout(io.StringIO()):
            (Path(directory) / "google-enabled.png").write_bytes(b"stale")
            self.assertEqual(runner.main(["--output-dir", directory]), 1)
            identity.assert_not_called()
            self.assertFalse(json.loads((Path(directory) / "summary.json").read_text())["passed"])


if __name__ == "__main__":
    unittest.main()
