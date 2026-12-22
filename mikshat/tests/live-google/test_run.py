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
from test_evidence import png  # Explicit unit fixture; production captures are never generated here.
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


def failure_manifest(state=None):
    return {"schemaVersion": 1, "sourceHead": HEAD, "case": runner.FULL_CASE, "completed": False,
            "language": "ar", "runtimeVersion": "27.0", "deviceModel": "iPhone", "phase": "baseline-camera",
            "capturedAt": 100, "file": runner.FAILURE_IMAGE, "state": state}


class FailureEvidenceTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.container, self.output = self.root / "container", self.root / "output"
        self.source = self.container / "Documents/MikshatLiveGoogleEvidence"
        self.source.mkdir(parents=True)
        self.output.mkdir()
        self.write_failure()

    def write_failure(self, value=None):
        (self.source / runner.FAILURE_METADATA).write_text(json.dumps(failure_manifest() if value is None else value))
        (self.source / runner.FAILURE_IMAGE).write_bytes(png())

    def collect(self):
        return runner.collect_failure_evidence(self.container, self.output, HEAD, "ar", 99, 103)

    def test_real_capture_copy_is_diagnostic_only_and_cannot_satisfy_success_manifest(self):
        with patch.object(runner, "verify_triplet", side_effect=AssertionError("Diagnostics must not run the success pixel gate")):
            result = self.collect()
        self.assertTrue(result["available"])
        self.assertTrue(result["diagnosticOnly"])
        self.assertEqual((result["width"], result["height"]), (60, 60))
        self.assertEqual({p.name for p in self.output.iterdir()}, {runner.FAILURE_METADATA, runner.FAILURE_IMAGE})
        self.assertEqual((self.output / runner.FAILURE_IMAGE).read_bytes(), (self.source / runner.FAILURE_IMAGE).read_bytes())
        saved = json.loads((self.output / runner.FAILURE_METADATA).read_text())
        self.assertIs(saved["completed"], False)
        with self.assertRaises(ValueError):
            runner.validate_manifest(saved, HEAD, "ar")
        self.assertNotIn(runner.FAILURE_IMAGE, runner.IMAGES)

    def test_partial_renderer_state_and_every_known_failure_phase_are_allowed(self):
        state = manifest()["phases"][0]["state"]
        state.update(language="", rendererReady=False, metalLayer=False, windowAttached=False, viewport=[], nativeZoom=0)
        for phase in runner.FAILURE_PHASES:
            value = failure_manifest(state)
            value["phase"] = phase
            self.assertEqual(runner.validate_failure_manifest(value, HEAD, "ar", 99, 103), value)
        self.write_failure(failure_manifest(state))
        self.assertTrue(self.collect()["available"])

    def test_identity_schema_time_and_credential_fields_are_rejected_without_export(self):
        changes = (("schemaVersion", True), ("sourceHead", "b" * 40), ("case", "other.test"),
                   ("language", "en"), ("runtimeVersion", "26.0"), ("deviceModel", "iPad"),
                   ("completed", True), ("phase", "https://fixture-private.test/token"), ("phase", []),
                   ("file", "../google-enabled.png"), ("capturedAt", True), ("capturedAt", float("nan")),
                   ("capturedAt", 1), ("capturedAt", 999))
        for field, replacement in changes:
            with self.subTest(field=field, replacement=replacement):
                value = failure_manifest()
                value[field] = replacement
                self.write_failure(value)
                self.assertEqual(self.collect(), {"available": False, "status": "invalid"})
                self.assertEqual(list(self.output.iterdir()), [])
        for value in (dict(failure_manifest(), url="https://fixture-private.test/key"),
                      {k: v for k, v in failure_manifest().items() if k != "state"}):
            self.write_failure(value)
            self.assertFalse(self.collect()["available"])
        text = json.dumps(failure_manifest())[:-1] + ',"phase":"map-renderer-ready"}'
        (self.source / runner.FAILURE_METADATA).write_text(text)
        self.assertFalse(self.collect()["available"], "Duplicate fields must not be silently accepted")
        self.assertEqual(list(self.output.iterdir()), [])

    def test_state_types_bounds_and_extra_fields_are_rejected(self):
        changes = (("bundleIdentifier", "com.mikshat.maps.debug"), ("language", "private-token"),
                   ("rendererReady", 1), ("viewport", [0, 0, 0]), ("viewport", [True, 0, 0, 0]),
                   ("viewport", [0, 0, float("inf"), 0]), ("viewport", [0, 0, 181, 0]),
                   ("nativeZoom", True), ("nativeZoom", -1), ("nativeZoom", 31),
                   ("nativeZoom", float("nan")), ("token", "fixture-private"))
        for field, replacement in changes:
            with self.subTest(field=field, replacement=replacement):
                state = manifest()["phases"][0]["state"]
                state[field] = replacement
                self.write_failure(failure_manifest(state))
                self.assertFalse(self.collect()["available"])
                self.assertEqual(list(self.output.iterdir()), [])

    def test_missing_failure_is_optional_and_invalid_png_or_oversized_files_export_nothing(self):
        (self.source / runner.FAILURE_METADATA).unlink()
        self.assertEqual(self.collect(), {"available": False, "status": "absent"})
        self.write_failure()
        (self.source / runner.FAILURE_IMAGE).write_bytes(b"not a PNG")
        self.assertEqual(self.collect()["status"], "invalid")
        self.assertEqual(list(self.output.iterdir()), [])
        self.write_failure()
        with (self.source / runner.FAILURE_IMAGE).open("wb") as stream:
            stream.truncate(runner.MAX_BYTES + 1)
        self.assertEqual(self.collect()["status"], "invalid")
        self.write_failure()
        (self.source / runner.FAILURE_METADATA).write_bytes(b"x" * (64 * 1024 + 1))
        self.assertEqual(self.collect()["status"], "invalid")
        (self.source / runner.FAILURE_METADATA).write_text("[" * 1500 + "0" + "]" * 1500)
        self.assertEqual(self.collect()["status"], "invalid", "Malformed deep JSON must not replace the original test failure")
        self.assertEqual(list(self.output.iterdir()), [])

    def test_symbolic_links_and_preexisting_destinations_cannot_escape_or_be_overwritten(self):
        for name in (runner.FAILURE_METADATA, runner.FAILURE_IMAGE):
            with self.subTest(name=name):
                original = self.source / name
                external = self.root / ("external-" + name)
                external.write_bytes(original.read_bytes())
                original.unlink()
                original.symlink_to(external)
                self.assertFalse(self.collect()["available"])
                original.unlink()
                self.write_failure()
                self.assertEqual(list(self.output.iterdir()), [])
        external = self.root / "do-not-overwrite.png"
        external.write_bytes(b"untouched")
        (self.output / runner.FAILURE_IMAGE).symlink_to(external)
        self.assertFalse(self.collect()["available"])
        self.assertEqual(external.read_bytes(), b"untouched")
        self.assertTrue((self.output / runner.FAILURE_IMAGE).is_symlink())
        self.assertFalse((self.output / runner.FAILURE_METADATA).exists())

    def test_partial_export_failure_cleans_only_its_own_files(self):
        original = Path.open
        def unavailable(path, *args, **kwargs):
            if path == self.output / runner.FAILURE_METADATA:
                raise OSError("fixture-private error that must not be exported")
            return original(path, *args, **kwargs)
        with patch.object(Path, "open", unavailable):
            self.assertEqual(self.collect(), {"available": False, "status": "invalid"})
        self.assertEqual(list(self.output.iterdir()), [])

    def test_documents_symlink_cannot_redirect_evidence_outside_the_simulator_container(self):
        outside = self.root / "outside"
        original_documents = self.container / "Documents"
        original_documents.rename(outside)
        original_documents.symlink_to(outside, target_is_directory=True)
        self.assertTrue((original_documents / "MikshatLiveGoogleEvidence" / runner.FAILURE_METADATA).is_file())
        self.assertFalse((original_documents / "MikshatLiveGoogleEvidence").resolve().is_relative_to(self.container.resolve()))
        self.assertEqual(self.collect(), {"available": False, "status": "invalid"})
        self.assertEqual(list(self.output.iterdir()), [])
        self.assertTrue((outside / "MikshatLiveGoogleEvidence" / runner.FAILURE_IMAGE).is_file())

    def test_container_ancestor_alias_remains_allowed_without_aliases_below_anchor(self):
        alias = self.root / "var-alias"
        alias.symlink_to(self.root, target_is_directory=True)
        result = runner.collect_failure_evidence(alias / "container", self.output, HEAD, "ar", 99, 103)
        self.assertTrue(result["available"], "A macOS-style ancestor alias must not reject the trusted container")
        self.assertEqual({p.name for p in self.output.iterdir()}, {runner.FAILURE_METADATA, runner.FAILURE_IMAGE})

    def test_failure_metadata_never_passes_native_gate_and_invalid_data_keeps_original_failure(self):
        for valid in (True, False):
            with self.subTest(valid=valid), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                container = root / "container"
                evidence = container / "Documents/MikshatLiveGoogleEvidence"
                evidence.mkdir(parents=True)
                def command(commands, stage, *args, **kwargs):
                    if stage == "actual-live-ui-test":
                        value = failure_manifest()
                        value.update(capturedAt=time.time(), sourceHead=HEAD if valid else "b" * 40)
                        (evidence / runner.FAILURE_METADATA).write_text(json.dumps(value))
                        (evidence / runner.FAILURE_IMAGE).write_bytes(png())
                        commands.events[(runner.CLASS, runner.CASE, "started")] += 1
                        commands.events[(runner.CLASS, runner.CASE, "failed")] += 1
                        return 65
                    return 0
                def metadata(args, **kwargs):
                    if "runtimes" in args:
                        return json.dumps({"runtimes": [{"isAvailable": True, "version": "27.0",
                                                         "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-0"}]}).encode()
                    if "get_app_container" in args:
                        return str(container).encode()
                    raise AssertionError("Unexpected metadata command")
                environment = {"MIKSHAT_LIVE_GOOGLE_OPT_IN": "1", "MIKSHAT_GOOGLE_IOS_API_KEY": "fixture-mobile-key"}
                with patch.dict(os.environ, environment, clear=True), patch.object(runner, "ROOT", root), \
                        patch.object(runner, "source_identity", return_value=HEAD), \
                        patch.object(runner.Commands, "run", command), patch.object(runner, "read_output", metadata), \
                        patch.object(runner, "built_products", return_value=(root / "App.app", root / "plan.xctestrun")), \
                        patch.object(runner, "create_booted_simulator", return_value="owned-simulator"), \
                        patch.object(runner, "cleanup_command", return_value=True), redirect_stdout(io.StringIO()):
                    status = runner.main(["--output-dir", str(root / "output")])
                summary = json.loads((root / "output/summary.json").read_text())
                self.assertEqual(status, 1)
                self.assertFalse(summary["passed"])
                self.assertFalse(summary["nativeCasePassed"])
                self.assertEqual(summary["failureEvidence"]["available"], valid)
                self.assertEqual(summary["failureType"], "FileNotFoundError",
                                 "Invalid optional diagnostics must not replace the missing normal manifest failure")
                self.assertTrue(all(not (root / "output" / name).exists() for name in runner.IMAGES))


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
