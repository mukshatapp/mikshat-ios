"""Bounded, observable subprocesses owned by the weather UIKit preflight."""

import json
import os
from pathlib import Path
import signal
import subprocess
import threading
import time


class ProbeDeadlineError(RuntimeError):
    pass


class ProbeStages:
    def __init__(self, directory, total_seconds=780, *, progress_seconds=30):
        self.directory = Path(directory)
        self.directory.mkdir(parents=True, exist_ok=True)
        self.started = time.monotonic()
        self.deadline = self.started + total_seconds
        self.total_seconds = total_seconds
        self.progress_seconds = progress_seconds
        self.phase = "initializing"
        self._journal_lock = threading.RLock()
        self._signals = {}

    def record(self, event, **fields):
        entry = {"event": event, "phase": self.phase,
                 "elapsedSeconds": round(time.monotonic() - self.started, 3), **fields}
        with self._journal_lock, (self.directory / "phases.jsonl").open("a", encoding="utf-8") as stream:
            stream.write(json.dumps(entry, sort_keys=True) + "\n")
            stream.flush()

    def budget(self, requested, *, cleanup=False):
        deadline = self.deadline + (30 if cleanup else 0)
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            self.record("deadline-exhausted", cleanup=cleanup)
            raise ProbeDeadlineError(f"Total preflight budget exhausted before {self.phase}")
        return min(requested, remaining)

    def install_signal_handlers(self):
        def interrupted(number, _frame):
            raise KeyboardInterrupt(f"Received signal {number} during {self.phase}")
        for number in (signal.SIGINT, signal.SIGTERM):
            self._signals[number] = signal.signal(number, interrupted)

    def close(self):
        for number, previous in self._signals.items():
            signal.signal(number, previous)
        self._signals.clear()

    @staticmethod
    def tail(path, limit=3500):
        try:
            with Path(path).open("rb") as stream:
                stream.seek(0, 2)
                stream.seek(max(0, stream.tell() - limit))
                return stream.read(limit).decode("utf-8", errors="replace")
        except OSError:
            return ""

    @staticmethod
    def terminate_owned_group(process):
        # Every process passed here was created below with start_new_session.
        # Its PID is its private group ID; no shared simulator service is killed.
        for number in (signal.SIGTERM, signal.SIGKILL):
            try:
                os.killpg(process.pid, number)
            except ProcessLookupError:
                pass
            except PermissionError as error:
                # Darwin can report EPERM for a group containing only zombies.
                # Reap our exited leader, then accept only an absent group.
                # Signal zero cannot kill an unrelated process if the ID is reused.
                if process.poll() is not None:
                    try:
                        os.killpg(process.pid, 0)
                    except ProcessLookupError:
                        return
                    except OSError:
                        pass
                raise error
            if number == signal.SIGTERM:
                # Do not reap the leader before killing remaining descendants:
                # keeping its PID reserved prevents group-ID reuse here.
                time.sleep(0.5)
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            pass

    def run(self, label, arguments, timeout, *, cwd=None, capture=False, check=True, cleanup=False,
            log_name=None):
        self.phase = label
        effective = self.budget(timeout, cleanup=cleanup)
        log_path = self.directory / (log_name or (label + ".log"))
        error_path = self.directory / (label + ".stderr.log")
        self.record("command-start", command=arguments, timeoutSeconds=round(effective, 3),
                    log=log_path.name, separateStderr=capture)
        print(f"Weather UIKit: {label} (limit {effective:.0f}s)", flush=True)
        stopped = threading.Event()
        process = None

        def progress():
            while not stopped.wait(self.progress_seconds):
                tail = self.tail(log_path)
                # Reading a tail can outlive the bounded join. Serialize the
                # stop check and journal write so it cannot follow a terminal
                # event or leak a previous command's heartbeat into a new phase.
                with self._journal_lock:
                    if stopped.is_set():
                        return
                    self.record("command-progress", pid=process.pid if process else None, log=log_path.name)
                print(f"Weather UIKit: {label} still running; log={log_path}\n{tail}", flush=True)

        thread = threading.Thread(target=progress, daemon=True)
        try:
            with log_path.open("w", encoding="utf-8") as log:
                # Keep JSON stdout separate from diagnostic stderr.
                with error_path.open("w", encoding="utf-8") if capture else open(os.devnull, "w") as error:
                    process = subprocess.Popen(arguments, cwd=cwd, stdout=log,
                                               stderr=error if capture else subprocess.STDOUT,
                                               text=True, start_new_session=True)
                    thread.start()
                    status = process.wait(timeout=effective)
            stopped.set()
            self.record("command-finished", pid=process.pid, exitStatus=status, log=log_path.name)
            print(f"Weather UIKit: {label} finished, exit={status}\n{self.tail(log_path)}", flush=True)
            stdout = log_path.read_text(errors="replace").strip() if capture else None
            if check and status != 0:
                raise subprocess.CalledProcessError(status, arguments, output=stdout)
            return subprocess.CompletedProcess(arguments, status, stdout=stdout)
        except (subprocess.TimeoutExpired, KeyboardInterrupt) as error:
            stopped.set()
            if process is not None:
                self.terminate_owned_group(process)
            self.record("command-interrupted", reason=type(error).__name__, message=str(error),
                        pid=process.pid if process else None, log=log_path.name)
            print(f"Weather UIKit: {label} interrupted: {error}\n{self.tail(log_path)}", flush=True)
            raise
        finally:
            stopped.set()
            if thread.is_alive():
                thread.join(timeout=1)

    def output(self, label, arguments, timeout=30, *, cwd=None):
        return self.run(label, arguments, timeout, cwd=cwd, capture=True).stdout
