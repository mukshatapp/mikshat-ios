#!/usr/bin/env python3
"""Publish bounded weather diagnostics before artifact upload can stall.

This reports existing evidence only. Missing final evidence remains unknown;
the original probe and its UIKit assertions remain the verification gate.
"""

import argparse
import json
import os
from pathlib import Path
import re
import sys


JSON_LIMIT = 1024 * 1024
JOURNAL_TAIL_LIMIT = 64 * 1024
LOG_TAIL_LIMIT = 8000
TERMINAL_RESULT_LIMIT = 2500


def read_tail(path, limit):
    try:
        with path.open("rb") as stream:
            stream.seek(0, 2)
            size = stream.tell()
            start = max(0, size - limit)
            stream.seek(start)
            data = stream.read(limit)
        return data.decode("utf-8", errors="replace"), start > 0, None
    except OSError as error:
        return "", False, type(error).__name__


def read_summary(path):
    try:
        with path.open("rb") as stream:
            data = stream.read(JSON_LIMIT + 1)
        if len(data) > JSON_LIMIT:
            return None, "summary.json exceeds the diagnostic size limit"
        value = json.loads(data)
        if not isinstance(value, dict) or not isinstance(value.get("passed"), bool):
            return None, "summary.json has no final boolean outcome"
        return value, None
    except (OSError, ValueError) as error:
        return None, "summary.json unavailable: " + type(error).__name__


def short(value, limit=1000):
    text = str(value).replace("\r", "\\r").replace("\n", "\\n")
    return text[:limit] + (" [truncated]" if len(text) > limit else "")


def count(value):
    return str(value) if type(value) is int and value >= 0 else "UNKNOWN"


def fenced(text):
    longest = max((len(match.group()) for match in re.finditer(r"`+", text)), default=0)
    fence = "`" * max(3, longest + 1)
    return fence + "text\n" + text + "\n" + fence


def stdout_line(line):
    return "Weather evidence | " + line.replace("##[", "##\\[")


def short_bytes(value, limit):
    text = str(value).replace("\r", "\\r").replace("\n", "\\n")
    data = text.encode("utf-8")
    suffix = " [truncated]"
    return (data[:limit - len(suffix)].decode("utf-8", errors="ignore") + suffix
            if len(data) > limit else text)


def terminal_result(summary, source_head, issue):
    # The enclosing process retains only its final 3500 output bytes. Keep the
    # real outcome after the log tails, including their stdout prefix overhead.
    lines = ["Workflow source: " + short_bytes(source_head or "UNKNOWN", 80)]
    failures = []
    if summary is None:
        lines += ["Probe outcome: UNKNOWN (final summary unavailable)",
                  "Classification: UNKNOWN", "Native cases started/expected: UNKNOWN / UNKNOWN", issue]
    else:
        lines += ["Probe reported passed: " + str(summary["passed"]).lower(),
                  "Probe source: " + short_bytes(summary.get("sourceHead", "UNKNOWN"), 80),
                  "Classification: " + short_bytes(summary.get("classification", "UNKNOWN"), 80),
                  "Failure/final phase: " + short_bytes(summary.get("lastPhase", "UNKNOWN"), 80)]
        native = summary.get("nativeExecution")
        native = native if isinstance(native, dict) else {}
        lines.append("Native cases started/expected: " + short_bytes(count(native.get("casesStarted")), 24)
                     + " / " + short_bytes(count(native.get("expectedTotal")), 24))
        executions = native.get("executionCounts")
        if isinstance(executions, list) and executions and isinstance(executions[-1], dict):
            lines.append("Last XCTest totals (executed/skipped/failures): "
                         + " / ".join(short_bytes(count(executions[-1].get(key)), 24)
                                      for key in ("executed", "skipped", "failures")))
        if summary.get("error"):
            lines.append("Primary error: " + short_bytes(summary["error"], 160))
        value = native.get("testFailures")
        failures = value if isinstance(value, list) else []

    def render(items):
        return "### Final weather UIKit result\n\n" + fenced("\n".join(items))

    def fits(items):
        output = "\n".join(stdout_line(line) for line in render(items).splitlines()) + "\n"
        return len(output.encode("utf-8")) <= TERMINAL_RESULT_LIMIT

    for index, failure in enumerate(failures):
        # Generated temporary paths and repeated test identities can consume
        # the entire tail. Retain the actual assertion and its viewport data.
        text = str(failure)
        assertion = re.search(r"\bXCTAssert\w+ failed\b[^\r\n]*", text)
        detail = short_bytes(assertion.group() if assertion else text, 360)
        remaining = len(failures) - index - 1
        omitted = [f"Additional failure records omitted: {remaining}"] if remaining else []
        if not fits(lines + ["Failure: " + detail] + omitted):
            lines.append(f"Additional failure records omitted: {len(failures) - index}")
            break
        lines.append("Failure: " + detail)
    return render(lines)


def build_report(directory, source_head=None):
    summary, issue = read_summary(directory / "summary.json")
    lines = ["Workflow source: " + short(source_head or "UNKNOWN")]
    if summary is None:
        lines += ["Probe outcome: UNKNOWN (final summary unavailable)",
                  "Native cases started/expected: UNKNOWN / UNKNOWN", issue]
    else:
        lines += ["Probe reported passed: " + str(summary["passed"]).lower(),
                  "Probe source: " + short(summary.get("sourceHead", "UNKNOWN")),
                  "Classification: " + short(summary.get("classification", "UNKNOWN")),
                  "Failure/final phase: " + short(summary.get("lastPhase", "UNKNOWN")),
                  "Elapsed seconds: " + short(summary.get("elapsedSeconds", "UNKNOWN"))]
        if summary.get("error"):
            lines.append("Primary error: " + short(summary["error"]))
        native = summary.get("nativeExecution")
        native = native if isinstance(native, dict) else {}
        lines.append("Native cases started/expected: " + count(native.get("casesStarted"))
                     + " / " + count(native.get("expectedTotal")))
        executions = native.get("executionCounts")
        if isinstance(executions, list) and executions and isinstance(executions[-1], dict):
            last = executions[-1]
            lines.append("Last XCTest totals (executed/skipped/failures): "
                         + " / ".join(count(last.get(key)) for key in ("executed", "skipped", "failures")))
        images = summary.get("nativeImages")
        if isinstance(images, dict):
            lines.append("Weather images recorded: " + count(images.get("nativeWeatherImages")))
        if summary.get("cleanupErrors"):
            lines.append("Cleanup errors: " + short(summary["cleanupErrors"]))

    journal, clipped, journal_error = read_tail(directory / "phases.jsonl", JOURNAL_TAIL_LIMIT)
    journal_lines = journal.splitlines()
    if clipped:
        journal_lines = journal_lines[1:]
    records = []
    invalid = 0
    for line in journal_lines:
        try:
            record = json.loads(line)
            if not isinstance(record, dict):
                raise ValueError("Journal record is not an object")
            records.append(record)
        except ValueError:
            invalid += 1
    if records:
        last = records[-1]
        lines.append("Last durable journal event: " + short(last.get("event", "UNKNOWN"))
                     + "; phase=" + short(last.get("phase", "UNKNOWN"))
                     + "; elapsed=" + short(last.get("elapsedSeconds", "UNKNOWN")))
    else:
        lines.append("Last durable journal event: UNKNOWN")
    if journal_error or invalid or clipped:
        lines.append("Journal diagnostics: " + short({"readError": journal_error,
                                                       "invalidTailRecords": invalid, "tailClipped": clipped}))

    sections = ["## Weather UIKit evidence", fenced("\n".join(lines)),
                "Diagnostic report only; a case inventory is not execution evidence."]
    candidates = [directory / "xcodebuild-weather-ui.log"]
    candidates += [directory / "simulator-boot" / name for name in
                   ("attempt-2-bootstatus.log", "attempt-2-create.log", "attempt-1-bootstatus.log")]
    shown = 0
    for path in candidates:
        if not path.exists():
            continue
        tail, clipped, error = read_tail(path, LOG_TAIL_LIMIT)
        sections.append("### " + str(path.relative_to(directory)))
        sections.append(fenced(tail if error is None else "Log unavailable: " + error))
        if clipped:
            sections.append("Only the final bounded log tail is shown.")
        shown += 1
        if shown == 2:
            break
    sections.append(terminal_result(summary, source_head, issue))
    return "\n\n".join(sections) + "\n", summary is not None


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir", type=Path, required=True)
    options = parser.parse_args(argv)
    report, complete = build_report(options.output_dir, os.environ.get("GITHUB_SHA"))
    options.output_dir.mkdir(parents=True, exist_ok=True)
    (options.output_dir / "evidence-report.txt").write_text(report, encoding="utf-8")
    # Modern commands require a line prefix, but the runner also recognizes the
    # legacy ##[ syntax anywhere in a line. Keep both forms inert in stdout.
    for line in report.splitlines():
        print(stdout_line(line), flush=True)
    step_summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if step_summary:
        with Path(step_summary).open("a", encoding="utf-8") as stream:
            stream.write(report)
    return 0 if complete else 1


if __name__ == "__main__":
    sys.exit(main())
