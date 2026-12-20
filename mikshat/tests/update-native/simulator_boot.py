#!/usr/bin/env python3
"""Boot an isolated simulator with one bounded, device-scoped recovery."""

from datetime import datetime, timezone
from contextlib import nullcontext
import json
import os
from pathlib import Path
import signal
import subprocess
import threading
import time
import uuid


BOOT_TIMEOUT_SECONDS = 300
MAX_ATTEMPTS = 2


class SimulatorBootError(RuntimeError):
    pass


def _terminate_owned_group(process):
    # Its unreaped leader keeps the private process-group ID reserved.
    for number in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(process.pid, number)
        except ProcessLookupError:
            pass
        except PermissionError as error:
            # XNU excludes zombies from group signalling and may return EPERM.
            # Accept this only after reaping our exited leader proves ESRCH.
            if process.poll() is not None:
                try:
                    os.killpg(process.pid, 0)
                except ProcessLookupError:
                    return
                except OSError:
                    pass
            raise error
        if number == signal.SIGTERM:
            time.sleep(0.5)
    try:
        process.wait(timeout=3)
    except subprocess.TimeoutExpired:
        pass


def run_owned_command(arguments, *, stdout, stderr, text, timeout, check):
    """Bound a CLI command and its descendants, never a shared service."""
    process = subprocess.Popen(arguments, stdout=stdout, stderr=stderr, text=text, start_new_session=True)
    try:
        status = process.wait(timeout=timeout)
    except (subprocess.TimeoutExpired, KeyboardInterrupt):
        _terminate_owned_group(process)
        raise
    if check and status != 0:
        raise subprocess.CalledProcessError(status, arguments)
    return subprocess.CompletedProcess(arguments, status)


class _Commands:
    def __init__(self, directory, report, deadline=None, cleanup_reserve=40):
        self.directory = directory
        self.report = report
        self.deadline = deadline
        self.cleanup_reserve = cleanup_reserve

    def run(self, label, arguments, timeout, *, check=True, progress=False, separate_stdout=False):
        log_path = self.directory / (label + ".log")
        stdout_path = self.directory / (label + ".stdout.log") if separate_stdout else log_path
        row = {"stage": label, "command": arguments, "timeoutSeconds": timeout,
               "log": log_path.name, "timedOut": False}
        if separate_stdout:
            row["stdoutLog"] = stdout_path.name
        self.report["commands"].append(row)
        started = time.monotonic()
        stopped = threading.Event()

        # Short preflights can opt into a whole-startup budget. Reserve both
        # cleanup commands for a known owned device; other callers retain
        # their original per-command limits and two-attempt behavior.
        if self.deadline is not None:
            reserve = 0 if label.endswith(("-shutdown", "-delete")) else self.cleanup_reserve
            remaining = self.deadline - started - reserve
            row["requestedTimeoutSeconds"] = timeout
            if remaining <= 0:
                row.update(timedOut=True, budgetExhausted=True, commandStarted=False, elapsedSeconds=0)
                row["error"] = "Total simulator-startup budget exhausted; command was not run"
                log_path.write_text(row["error"] + "\n", encoding="utf-8")
                raise subprocess.TimeoutExpired(arguments, 0)
            timeout = min(timeout, remaining)
            row["timeoutSeconds"] = timeout
        row["commandStarted"] = True

        def heartbeat():
            while not stopped.wait(30):
                print(f"Simulator startup: {label} still running ({time.monotonic() - started:.0f}s); "
                      f"progress log: {log_path}", flush=True)

        thread = threading.Thread(target=heartbeat, daemon=True) if progress or self.deadline is not None else None
        print(f"Simulator startup: {label} (limit {timeout}s)", flush=True)
        if thread:
            thread.start()
        try:
            with log_path.open("w", encoding="utf-8") as log:
                with stdout_path.open("w", encoding="utf-8") if separate_stdout else nullcontext(log) as stdout:
                    result = run_owned_command(arguments, stdout=stdout,
                                               stderr=log if separate_stdout else subprocess.STDOUT,
                                               text=True, timeout=timeout, check=False)
            row["exitCode"] = result.returncode
            if check and result.returncode != 0:
                raise subprocess.CalledProcessError(result.returncode, arguments)
            return stdout_path.read_text(errors="replace").strip()
        except subprocess.TimeoutExpired:
            row["timedOut"] = True
            row["error"] = f"Command exceeded {timeout}s"
            raise
        except OSError as error:
            row["error"] = str(error)
            raise
        finally:
            stopped.set()
            if thread:
                thread.join(timeout=1)
            row["elapsedSeconds"] = round(time.monotonic() - started, 3)
            print(f"Simulator startup: {label} finished after {row['elapsedSeconds']:.3f}s", flush=True)


def _diagnostics(commands, attempt, timeout=15):
    for suffix, arguments in (
        ("devices", ["xcrun", "simctl", "list", "--json", "devices"]),
        ("runtimes", ["xcrun", "simctl", "list", "--json", "runtimes"]),
        ("service", ["log", "show", "--last", "3m", "--style", "compact",
                     "--predicate", 'process == "CoreSimulatorService"']),
    ):
        try:
            commands.run(f"attempt-{attempt}-diagnostic-{suffix}", arguments, timeout, check=False)
        except (OSError, subprocess.SubprocessError):
            # Failed diagnostics must not replace the original startup failure.
            pass


def _cleanup(commands, attempt, udid, timeout=20):
    for operation in ("shutdown", "delete"):
        try:
            commands.run(f"attempt-{attempt}-{operation}", ["xcrun", "simctl", operation, udid],
                         timeout, check=False)
        except (OSError, subprocess.SubprocessError):
            pass


def create_booted_simulator(name, device_type, runtime, evidence_dir, boot_timeout=BOOT_TIMEOUT_SECONDS,
                            *, total_timeout=None, command_timeout=60, diagnostic_timeout=15, cleanup_timeout=20):
    """Return an owned, ready UDID; the caller must clean it after its tests.

    Failed devices are diagnosed and cleaned here. Recovery never stops another
    device or resets the shared CoreSimulator service. Successful startup is not
    evidence that any native test passed.
    """
    if not isinstance(boot_timeout, (int, float)) or isinstance(boot_timeout, bool) or not 0 < boot_timeout <= 300:
        raise ValueError("Simulator boot timeout must be positive and at most 300 seconds")
    for label, value, maximum in (("command", command_timeout, 60),
                                  ("diagnostic", diagnostic_timeout, 15),
                                  ("cleanup", cleanup_timeout, 20)):
        if not isinstance(value, (int, float)) or isinstance(value, bool) or not 0 < value <= maximum:
            raise ValueError(f"Simulator {label} timeout must be positive and at most {maximum} seconds")
    if total_timeout is not None and (not isinstance(total_timeout, (int, float)) or isinstance(total_timeout, bool)
                                      or not 2 * cleanup_timeout < total_timeout <= 900):
        raise ValueError("Total simulator-startup budget must exceed both cleanup limits and be at most 900 seconds")
    directory = Path(evidence_dir).resolve()
    directory.mkdir(parents=True, exist_ok=True)
    report = {"schemaVersion": 1, "passed": False, "recovered": False,
              "startedAt": datetime.now(timezone.utc).isoformat(),
              "bootTimeoutSeconds": boot_timeout, "maxAttempts": MAX_ATTEMPTS,
              "commandTimeoutSeconds": command_timeout, "diagnosticTimeoutSeconds": diagnostic_timeout,
              "cleanupTimeoutSeconds": cleanup_timeout,
              "attempts": [], "commands": []}
    started = time.monotonic()
    if total_timeout is not None:
        report["totalTimeoutSeconds"] = total_timeout
    commands = _Commands(directory, report, None if total_timeout is None else started + total_timeout,
                         cleanup_reserve=2 * cleanup_timeout)
    try:
        for number in range(1, MAX_ATTEMPTS + 1):
            attempt = {"number": number, "passed": False}
            report["attempts"].append(attempt)
            udid = None
            try:
                created = commands.run(f"attempt-{number}-create", ["xcrun", "simctl", "create",
                                       f"{name} (startup {number})", device_type, runtime], command_timeout,
                                       separate_stdout=True)
                # Never pass malformed command output to destructive cleanup.
                udid = str(uuid.UUID(created)).upper()
                attempt["udid"] = udid
                commands.run(f"attempt-{number}-boot", ["xcrun", "simctl", "boot", udid], command_timeout)
                commands.run(f"attempt-{number}-bootstatus", ["xcrun", "simctl", "bootstatus", udid, "-b"],
                             boot_timeout, progress=True)
                attempt["passed"] = True
                report.update(passed=True, recovered=number > 1, udid=udid)
                return udid
            except (OSError, ValueError, subprocess.SubprocessError) as error:
                attempt["error"] = str(error)
                print(f"Simulator startup attempt {number}/{MAX_ATTEMPTS} failed: {error}", flush=True)
                _diagnostics(commands, number, diagnostic_timeout)
                if udid:
                    _cleanup(commands, number, udid, cleanup_timeout)
                if number < MAX_ATTEMPTS:
                    print("Retrying startup once with a new isolated simulator; no test was accepted.", flush=True)
            except KeyboardInterrupt:
                attempt["error"] = "Simulator startup was interrupted"
                if udid:
                    _cleanup(commands, number, udid, cleanup_timeout)
                raise
        raise SimulatorBootError(f"Simulator startup failed after {MAX_ATTEMPTS} bounded attempts. "
                                 f"Inspect {directory / 'simulator-boot.json'} and its progress logs.")
    finally:
        report["attemptsExecuted"] = sum(row["stage"].endswith("-create") and row.get("commandStarted", False)
                                         for row in report["commands"])
        report["elapsedSeconds"] = round(time.monotonic() - started, 3)
        (directory / "simulator-boot.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

