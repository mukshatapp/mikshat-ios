#!/usr/bin/env python3
"""Boot an isolated simulator with one bounded, device-scoped recovery."""

from datetime import datetime, timezone
from contextlib import nullcontext
import json
from pathlib import Path
import subprocess
import threading
import time
import uuid


BOOT_TIMEOUT_SECONDS = 300
MAX_ATTEMPTS = 2


class SimulatorBootError(RuntimeError):
    pass


class _Commands:
    def __init__(self, directory, report):
        self.directory = directory
        self.report = report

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

        def heartbeat():
            while not stopped.wait(30):
                print(f"Simulator startup: {label} still running ({time.monotonic() - started:.0f}s); "
                      f"progress log: {log_path}", flush=True)

        thread = threading.Thread(target=heartbeat, daemon=True) if progress else None
        print(f"Simulator startup: {label} (limit {timeout}s)", flush=True)
        if thread:
            thread.start()
        try:
            with log_path.open("w", encoding="utf-8") as log:
                with stdout_path.open("w", encoding="utf-8") if separate_stdout else nullcontext(log) as stdout:
                    result = subprocess.run(arguments, stdout=stdout,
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


def _diagnostics(commands, attempt):
    for suffix, arguments in (
        ("devices", ["xcrun", "simctl", "list", "--json", "devices"]),
        ("runtimes", ["xcrun", "simctl", "list", "--json", "runtimes"]),
        ("service", ["log", "show", "--last", "3m", "--style", "compact",
                     "--predicate", 'process == "CoreSimulatorService"']),
    ):
        try:
            commands.run(f"attempt-{attempt}-diagnostic-{suffix}", arguments, 15, check=False)
        except (OSError, subprocess.SubprocessError):
            # Failed diagnostics must not replace the original startup failure.
            pass


def _cleanup(commands, attempt, udid):
    for operation in ("shutdown", "delete"):
        try:
            commands.run(f"attempt-{attempt}-{operation}", ["xcrun", "simctl", operation, udid],
                         20, check=False)
        except (OSError, subprocess.SubprocessError):
            pass


def create_booted_simulator(name, device_type, runtime, evidence_dir, boot_timeout=BOOT_TIMEOUT_SECONDS):
    """Return an owned, ready UDID; the caller must clean it after its tests.

    Failed devices are diagnosed and cleaned here. Recovery never stops another
    device or resets the shared CoreSimulator service. Successful startup is not
    evidence that any native test passed.
    """
    if not isinstance(boot_timeout, (int, float)) or isinstance(boot_timeout, bool) or not 0 < boot_timeout <= 300:
        raise ValueError("Simulator boot timeout must be positive and at most 300 seconds")
    directory = Path(evidence_dir).resolve()
    directory.mkdir(parents=True, exist_ok=True)
    report = {"schemaVersion": 1, "passed": False, "recovered": False,
              "startedAt": datetime.now(timezone.utc).isoformat(),
              "bootTimeoutSeconds": boot_timeout, "maxAttempts": MAX_ATTEMPTS,
              "attempts": [], "commands": []}
    commands = _Commands(directory, report)
    started = time.monotonic()
    try:
        for number in range(1, MAX_ATTEMPTS + 1):
            attempt = {"number": number, "passed": False}
            report["attempts"].append(attempt)
            udid = None
            try:
                created = commands.run(f"attempt-{number}-create", ["xcrun", "simctl", "create",
                                       f"{name} (startup {number})", device_type, runtime], 60,
                                       separate_stdout=True)
                # Never pass malformed command output to destructive cleanup.
                udid = str(uuid.UUID(created)).upper()
                attempt["udid"] = udid
                commands.run(f"attempt-{number}-boot", ["xcrun", "simctl", "boot", udid], 60)
                commands.run(f"attempt-{number}-bootstatus", ["xcrun", "simctl", "bootstatus", udid, "-b"],
                             boot_timeout, progress=True)
                attempt["passed"] = True
                report.update(passed=True, recovered=number > 1, udid=udid)
                return udid
            except (OSError, ValueError, subprocess.SubprocessError) as error:
                attempt["error"] = str(error)
                print(f"Simulator startup attempt {number}/{MAX_ATTEMPTS} failed: {error}", flush=True)
                _diagnostics(commands, number)
                if udid:
                    _cleanup(commands, number, udid)
                if number < MAX_ATTEMPTS:
                    print("Retrying startup once with a new isolated simulator; no test was accepted.", flush=True)
        raise SimulatorBootError(f"Simulator startup failed after {MAX_ATTEMPTS} bounded attempts. "
                                 f"Inspect {directory / 'simulator-boot.json'} and its progress logs.")
    finally:
        report["elapsedSeconds"] = round(time.monotonic() - started, 3)
        (directory / "simulator-boot.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

