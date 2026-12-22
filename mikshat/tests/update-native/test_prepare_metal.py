import contextlib
import io
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

import prepare_metal


class MetalPreflightTests(unittest.TestCase):
    def check(self, working_after=0, download_status=0, xcode_working_after=None):
        calls, downloads = [], 0
        if xcode_working_after is None:
            xcode_working_after = working_after
        def run(args, **kwargs):
            nonlocal downloads
            calls.append(args)
            status, stdout, stderr = 0, "", ""
            if args == ["xcodebuild", "-version"]:
                stdout = "Xcode 27.0\nBuild version 27A266a\n"
            elif "--show-sdk-path" in args:
                stdout = "/selected/Xcode27/SDKs/" + args[2] + ".sdk\n"
            elif "-downloadComponent" in args:
                downloads += 1
                status = download_status
                stderr = "Failed fetching catalog for assetType MetalToolchain" if status else ""
            elif "metal" in args and "--find" not in args:
                if downloads >= working_after:
                    Path(args[args.index("-o") + 1]).write_bytes(b"compiled-metal-artifact")
                else:
                    status, stderr = 1, "missing Metal Toolchain"
            elif args[:2] == ["xcodebuild", "build"]:
                self.assertEqual(kwargs["timeout"], 60)
                if downloads >= xcode_working_after:
                    products = Path(next(arg.split("=", 1)[1] for arg in args
                                         if arg.startswith("CONFIGURATION_BUILD_DIR=")))
                    products.mkdir(parents=True)
                    (products / "shaders_metal.metallib").write_bytes(b"actual-target-product")
                else:
                    status, stderr = 65, "cannot execute tool 'metal' due to missing Metal Toolchain"
            return subprocess.CompletedProcess(args, status, stdout=stdout, stderr=stderr)
        def popen(args, **kwargs):
            self.assertTrue(kwargs["start_new_session"])
            result = run(args, timeout=60)
            kwargs["stdout"].write(result.stdout.encode())
            kwargs["stderr"].write(result.stderr.encode())
            return Mock(returncode=result.returncode, wait=Mock(return_value=result.returncode))
        with tempfile.TemporaryDirectory() as temp, patch.object(prepare_metal.subprocess, "run", side_effect=run), \
                patch.object(prepare_metal.subprocess, "Popen", side_effect=popen), \
                patch.object(prepare_metal.time, "sleep") as sleep:
            report = prepare_metal.prepare(Path(temp))
            self.assertTrue((Path(temp) / "preflight.log").is_file())
            self.assertTrue((Path(temp) / "summary.json").is_file())
            self.assertFalse(list(Path(temp).glob("xcode-metal-*")), "Only owned project products must be removed")
            backoffs = [entry.args[0] for entry in sleep.call_args_list]
        return report, calls, backoffs

    def test_installed_compiler_flushes_cache_and_compiles_both_sdks_without_download(self):
        report, calls, backoffs = self.check()
        self.assertTrue(report["passed"])
        self.assertEqual(report["downloadAttempts"], 0)
        self.assertFalse(any("-runFirstLaunch" in args or "-downloadComponent" in args for args in calls))
        first_compile = next(index for index, args in enumerate(calls) if "-c" in args)
        self.assertLess(calls.index(["xcrun", "-k"]), first_compile)
        self.assertLess(calls.index(["xcrun", "simctl", "runtime", "list"]), first_compile)
        self.assertEqual({args[2] for args in calls if "-c" in args}, set(prepare_metal.PLATFORMS))
        self.assertEqual(sum("metal" in args and "-target" in args and "-c" not in args for args in calls), 2)
        project_calls = [args for args in calls if args[:2] == ["xcodebuild", "build"]]
        self.assertEqual(len(project_calls), 1)
        project = project_calls[0]
        self.assertEqual(project[project.index("-project") + 1], str(prepare_metal.SHADERS_PROJECT))
        self.assertEqual(project[project.index("-target") + 1], "shaders_metal")
        self.assertEqual(project[project.index("-configuration") + 1], "Release")
        self.assertEqual(project[project.index("-sdk") + 1], "iphonesimulator")
        self.assertIn("ARCHS=arm64", project)
        self.assertIn("EXCLUDED_ARCHS=x86_64", project)
        self.assertIn("CODE_SIGNING_ALLOWED=NO", project)
        self.assertTrue(report["functionalChecks"][0]["xcodeProjectPassed"])
        self.assertFalse(backoffs)

    def test_xcrun_success_does_not_skip_xcode_toolchain_recovery(self):
        report, calls, backoffs = self.check(working_after=0, xcode_working_after=2, download_status=70)
        self.assertTrue(report["passed"])
        self.assertEqual(report["downloadAttempts"], 2)
        checks = report["functionalChecks"]
        self.assertTrue(all(all(entry["platforms"].values()) and entry["xcodeProjectChecked"] for entry in checks))
        self.assertEqual([entry["xcodeProjectPassed"] for entry in checks], [False, False, False, True])
        self.assertEqual([entry["passed"] for entry in checks], [False, False, False, True])
        self.assertEqual(sum(args[:2] == ["xcodebuild", "build"] for args in calls), 4)
        self.assertEqual(backoffs, [5])

    def test_permanent_xcode_project_failure_blocks_even_when_xcrun_and_download_succeed(self):
        report, calls, backoffs = self.check(working_after=0, xcode_working_after=99)
        self.assertFalse(report["passed"])
        self.assertEqual(report["downloadAttempts"], 3)
        self.assertTrue(all(all(entry["platforms"].values()) for entry in report["functionalChecks"]))
        self.assertTrue(all(not entry["xcodeProjectPassed"] for entry in report["functionalChecks"]))
        self.assertEqual(backoffs, [5, 15])
        self.assertIn("simulator shader library", report["error"])

    def test_catalog_failure_then_second_attempt_installs_working_compiler(self):
        report, calls, backoffs = self.check(working_after=2, download_status=70)
        self.assertTrue(report["passed"], "Functional compilers decide success even after nonzero downloader output")
        self.assertEqual(report["downloadAttempts"], 2)
        self.assertEqual([entry["passed"] for entry in report["functionalChecks"]], [False, False, False, True])
        self.assertEqual(backoffs, [5])
        self.assertTrue(any(entry.get("exitStatus") == 70 and "catalog" in entry["stderr"] for entry in report["commands"]))

    def test_permanent_compile_failure_blocks_even_when_download_exits_zero(self):
        report, calls, backoffs = self.check(working_after=99)
        self.assertFalse(report["passed"])
        self.assertEqual(report["downloadAttempts"], 3)
        self.assertEqual(backoffs, [5, 15])
        self.assertIn("could not compile and link", report["error"])

    def test_zero_exit_without_fresh_outputs_cannot_reuse_stale_artifacts(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            for platform in prepare_metal.PLATFORMS:
                for suffix in (".air", ".metallib"):
                    (directory / (platform + suffix)).write_bytes(b"stale artifact")
            report = {"commands": [], "functionalChecks": []}
            with patch.object(prepare_metal.subprocess, "run", return_value=subprocess.CompletedProcess(
                    [], 0, stdout="/selected/SDK", stderr="")):
                passed = prepare_metal.functional_check(directory, report, directory / "preflight.log", 0)
            self.assertFalse(passed)
            self.assertFalse(list(directory.glob("*.air")))
            self.assertFalse(list(directory.glob("*.metallib")))

    def test_timed_out_command_retains_partial_streams_and_does_not_become_success(self):
        report = {"commands": []}
        with tempfile.TemporaryDirectory() as temp, patch.object(prepare_metal.subprocess, "run", side_effect=
                subprocess.TimeoutExpired(["tool"], 30, output=b"partial stdout", stderr=b"partial stderr")):
            log = Path(temp) / "preflight.log"
            entry = prepare_metal.run(["tool"], report, log)
            self.assertIn("partial stderr", log.read_text())
        self.assertTrue(entry["timedOut"])
        self.assertIsNone(entry["exitStatus"])
        self.assertEqual(entry["stdout"], "partial stdout")

    def test_xcode_zero_exit_requires_fresh_nonempty_target_product_and_cleans_owned_products(self):
        for status, output in ((0, None), (0, b""), (65, b"failed partial library"), (0, b"fresh compiled library")):
            with self.subTest(status=status, output=output), tempfile.TemporaryDirectory() as temp:
                directory = Path(temp)
                existing = directory / "shaders_metal.metallib"
                existing.write_bytes(b"preexisting unrelated artifact")
                report = {"commands": []}
                def popen(args, **kwargs):
                    products = Path(next(arg.split("=", 1)[1] for arg in args
                                         if arg.startswith("CONFIGURATION_BUILD_DIR=")))
                    self.assertFalse((products / "shaders_metal.metallib").exists())
                    if output is not None:
                        products.mkdir(parents=True)
                        (products / "shaders_metal.metallib").write_bytes(output)
                    return Mock(returncode=status, wait=Mock(return_value=status))
                with patch.object(prepare_metal.subprocess, "Popen", side_effect=popen):
                    passed = prepare_metal.xcode_project_check(directory, report, directory / "preflight.log")
                self.assertEqual(passed, status == 0 and bool(output))
                self.assertEqual(existing.read_bytes(), b"preexisting unrelated artifact")
                self.assertFalse(list(directory.glob("xcode-metal-*")))

    def test_xcode_timeout_cleans_only_owned_products_and_cannot_pass(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            existing = directory / "keep.txt"
            existing.write_text("untouched")
            report = {"commands": []}
            process = Mock(returncode=None, wait=Mock(side_effect=subprocess.TimeoutExpired(["xcodebuild", "build"], 60)))
            with patch.object(prepare_metal.subprocess, "Popen", return_value=process), \
                    patch.object(prepare_metal, "_terminate_owned_group") as terminate:
                passed = prepare_metal.xcode_project_check(directory, report, directory / "preflight.log")
            terminate.assert_called_once_with(process)
            self.assertFalse(passed)
            self.assertTrue(report["commands"][0]["timedOut"])
            self.assertFalse(list(directory.glob("xcode-metal-*")))
            self.assertEqual(existing.read_text(), "untouched")

    def test_xcode_interrupt_stops_owned_group_before_product_cleanup_and_restores_signal_handler(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            report = {"commands": []}
            process = Mock(returncode=None, wait=Mock(side_effect=KeyboardInterrupt("cancelled")))
            previous = signal.getsignal(signal.SIGTERM)
            def stopped(owned):
                self.assertIs(owned, process)
                self.assertEqual(len(list(directory.glob("xcode-metal-*"))), 1,
                                 "Owned processes must stop before their products are removed")
            with patch.object(prepare_metal.subprocess, "Popen", return_value=process) as popen, \
                    patch.object(prepare_metal, "_terminate_owned_group", side_effect=stopped):
                with self.assertRaises(KeyboardInterrupt):
                    prepare_metal.xcode_project_check(directory, report, directory / "preflight.log")
            self.assertTrue(popen.call_args.kwargs["start_new_session"])
            self.assertTrue(report["commands"][0]["cancelled"])
            self.assertFalse(list(directory.glob("xcode-metal-*")))
            self.assertEqual(signal.getsignal(signal.SIGTERM), previous)

    def test_owned_build_reads_only_bounded_tails_before_cleanup(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            report = {"commands": []}
            def popen(args, **kwargs):
                kwargs["stdout"].write(b"x" * (prepare_metal.OUTPUT_LIMIT * 2) + b"stdout-tail")
                kwargs["stderr"].write(b"y" * (prepare_metal.OUTPUT_LIMIT * 2) + b"stderr-tail")
                return Mock(returncode=65, wait=Mock(return_value=65))
            with patch.object(prepare_metal.subprocess, "Popen", side_effect=popen):
                result = prepare_metal.run_owned_build(["xcodebuild", "build"], directory, report,
                                                       directory / "preflight.log")
            self.assertEqual(len(result["stdout"]), prepare_metal.OUTPUT_LIMIT)
            self.assertEqual(len(result["stderr"]), prepare_metal.OUTPUT_LIMIT)
            self.assertTrue(result["stdout"].endswith("stdout-tail"))
            self.assertTrue(result["stderr"].endswith("stderr-tail"))


@unittest.skipUnless(os.name == "posix", "Native Metal builds run on macOS")
class MetalOwnedProcessTests(unittest.TestCase):
    def fixture(self, directory):
        heartbeat, identities = directory / "heartbeat", directory / "owned-pids.json"
        descendant = ("import signal,time; from pathlib import Path; "
                      "signal.signal(signal.SIGTERM,signal.SIG_IGN); "
                      f"stream=Path({str(heartbeat)!r}).open('ab',buffering=0)\n"
                      "for _ in range(3000): stream.write(b'x'); time.sleep(0.01)\n")
        leader = ("import json,os,subprocess,sys,time; from pathlib import Path; "
                  f"child=subprocess.Popen([sys.executable,'-u','-c',{descendant!r}]); "
                  f"Path({str(identities)!r}).write_text(json.dumps([os.getpid(),child.pid])); "
                  "print('owned-child',child.pid,flush=True); time.sleep(30)")
        return [sys.executable, "-u", "-c", leader], heartbeat, identities

    def assert_stopped(self, heartbeat, identities):
        import json
        self.assertTrue(heartbeat.exists(), "The descendant must actually start writing")
        for pid in json.loads(identities.read_text()):
            state = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True,
                                   text=True, timeout=2).stdout.strip()
            self.assertTrue(not state or state.startswith("Z"), "Owned build descendants must have exited")
        size = heartbeat.stat().st_size
        time.sleep(0.1)
        self.assertEqual(heartbeat.stat().st_size, size, "No owned descendant may keep writing after return/cancellation")

    def cleanup_fixture(self, identities):
        import json
        if identities.exists():
            for pid in json.loads(identities.read_text()):
                try:
                    os.kill(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass

    def test_real_timeout_stops_owned_writer_before_returning(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            args, heartbeat, identities = self.fixture(directory)
            report = {"commands": []}
            try:
                with contextlib.redirect_stdout(io.StringIO()):
                    result = prepare_metal.run_owned_build(args, directory, report, directory / "preflight.log", timeout=0.6)
                self.assertTrue(result["timedOut"])
                self.assertIn("owned-child", result["stdout"])
                self.assert_stopped(heartbeat, identities)
            finally:
                self.cleanup_fixture(identities)

    def test_parent_sigterm_stops_nested_group_before_outer_kill_grace_expires(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            args, heartbeat, identities = self.fixture(directory)
            runner = ("import sys; from pathlib import Path; "
                      f"sys.path.insert(0,{str(Path(prepare_metal.__file__).parent)!r}); import prepare_metal\n"
                      "try:\n"
                      f" prepare_metal.run_owned_build({args!r},Path({temp!r}),{{'commands':[]}},Path({str(directory / 'preflight.log')!r}))\n"
                      "except KeyboardInterrupt: pass\n")
            parent = subprocess.Popen([sys.executable, "-u", "-c", runner], stdout=subprocess.DEVNULL,
                                      stderr=subprocess.DEVNULL, start_new_session=True)
            try:
                deadline = time.monotonic() + 5
                while not heartbeat.exists() and parent.poll() is None and time.monotonic() < deadline:
                    time.sleep(0.01)
                self.assertTrue(heartbeat.exists(), "The nested build must start before cancellation")
                parent.send_signal(signal.SIGTERM)
                # Simulate the outer verifier killing its helper before the
                # existing 0.5s normal owned-group cleanup grace has elapsed.
                time.sleep(0.1)
                if parent.poll() is None:
                    parent.kill()
                parent.wait(timeout=2)
                self.assert_stopped(heartbeat, identities)
            finally:
                if parent.poll() is None:
                    parent.kill()
                    parent.wait(timeout=2)
                self.cleanup_fixture(identities)


if __name__ == "__main__":
    unittest.main()
