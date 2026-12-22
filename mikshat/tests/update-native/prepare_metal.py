#!/usr/bin/env python3
"""Check the selected Xcode's Metal compiler before native tests and archiving."""

import argparse
import json
import os
from pathlib import Path
import shlex
import signal
import subprocess
import tempfile
import time

from simulator_boot import _terminate_owned_group


PLATFORMS = {"iphonesimulator": "air64-apple-ios15.0-simulator", "iphoneos": "air64-apple-ios15.0"}
OUTPUT_LIMIT = 256 * 1024
SHADERS_PROJECT = Path(__file__).resolve().parents[3] / "xcode/shaders/shaders.xcodeproj"


def output_text(value):
    if isinstance(value, bytes):
        value = value.decode(errors="replace")
    return str(value or "")[:OUTPUT_LIMIT]


def run(args, report, log, timeout=30):
    entry = {"command": args, "timeoutSeconds": timeout, "timedOut": False}
    print("$ " + shlex.join(args), flush=True)
    try:
        result = subprocess.run(args, text=True, capture_output=True, timeout=timeout)
        entry.update(exitStatus=result.returncode, stdout=output_text(result.stdout), stderr=output_text(result.stderr))
    except subprocess.TimeoutExpired as error:
        entry.update(exitStatus=None, timedOut=True, stdout=output_text(error.output),
                     stderr=output_text(error.stderr), error=str(error))
    except OSError as error:
        entry.update(exitStatus=None, stdout="", stderr="", error=str(error))
    report["commands"].append(entry)
    with log.open("a") as stream:
        stream.write("\n$ " + shlex.join(args) + "\n" + json.dumps(entry, ensure_ascii=False, indent=2) + "\n")
    print("exit=" + str(entry["exitStatus"]) + " timedOut=" + str(entry["timedOut"]), flush=True)
    if entry["exitStatus"] != 0:
        print((entry["stderr"] or entry["stdout"] or entry.get("error", ""))[-4000:], flush=True)
    return entry


def read_tail(path):
    try:
        with path.open("rb") as stream:
            stream.seek(0, 2)
            stream.seek(max(0, stream.tell() - OUTPUT_LIMIT))
            return stream.read(OUTPUT_LIMIT).decode(errors="replace")
    except FileNotFoundError:
        return ""


def run_owned_build(args, directory, report, log, timeout=60):
    entry = {"command": args, "timeoutSeconds": timeout, "timedOut": False, "exitStatus": None}
    stdout, stderr = directory / "xcode.stdout", directory / "xcode.stderr"
    process, cancelled = None, None
    print("$ " + shlex.join(args), flush=True)

    def interrupted(number, _frame):
        nonlocal cancelled
        cancelled = number
        if process is not None:
            # Our unreaped leader reserves this private process-group ID. Kill
            # immediately: the outer verifier gives this helper only 0.5s after
            # SIGTERM, less than the normal owned-group cleanup grace period.
            if process.returncode is None:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            raise KeyboardInterrupt("Metal shader build interrupted by signal " + str(number))

    previous = signal.signal(signal.SIGTERM, interrupted)
    try:
        with stdout.open("wb") as output, stderr.open("wb") as errors:
            process = subprocess.Popen(args, stdout=output, stderr=errors, start_new_session=True)
            # A signal during Popen must not leave the newly created group out
            # of cancellation; the handler records it until ownership is known.
            if cancelled is not None:
                interrupted(cancelled, None)
            entry["exitStatus"] = process.wait(timeout=timeout)
    except subprocess.TimeoutExpired as error:
        if process is not None and process.returncode is None:
            _terminate_owned_group(process)
        entry.update(timedOut=True, error=str(error))
    except KeyboardInterrupt as error:
        if process is not None and process.returncode is None:
            _terminate_owned_group(process)
        entry.update(cancelled=True, error=str(error))
        raise
    except OSError as error:
        if process is not None and process.returncode is None:
            _terminate_owned_group(process)
        entry["error"] = str(error)
    finally:
        signal.signal(signal.SIGTERM, previous)
        entry.update(stdout=read_tail(stdout), stderr=read_tail(stderr))
        report["commands"].append(entry)
        with log.open("a") as stream:
            stream.write("\n$ " + shlex.join(args) + "\n" + json.dumps(entry, ensure_ascii=False, indent=2) + "\n")
        print("exit=" + str(entry["exitStatus"]) + " timedOut=" + str(entry["timedOut"]), flush=True)
        if entry["exitStatus"] != 0:
            print((entry["stderr"] or entry["stdout"] or entry.get("error", ""))[-4000:], flush=True)
    return entry


def xcode_project_check(directory, report, log):
    # xcrun can find a functional compiler while Xcode's Metal-library build
    # path still reports a missing downloadable toolchain. Exercise the actual
    # application shader target through Xcode, in the live verifier's Release
    # simulator architecture. A new owned directory prevents stale success and
    # is removed on every exit; no project or shared build products are cleaned.
    with tempfile.TemporaryDirectory(prefix="xcode-metal-", dir=directory) as temporary:
        build = Path(temporary)
        products = build / "products"
        library = products / "shaders_metal.metallib"
        result = run_owned_build(["xcodebuild", "build", "-project", str(SHADERS_PROJECT),
                                  "-target", "shaders_metal", "-configuration", "Release", "-sdk", "iphonesimulator",
                                  "ARCHS=arm64", "EXCLUDED_ARCHS=x86_64", "CODE_SIGNING_REQUIRED=NO", "CODE_SIGNING_ALLOWED=NO",
                                  "CONFIGURATION_BUILD_DIR=" + str(products), "SYMROOT=" + str(products),
                                  "OBJROOT=" + str(build / "intermediates")], build, report, log)
        return (result["exitStatus"] == 0 and not library.is_symlink()
                and library.is_file() and library.stat().st_size > 0)


def functional_check(directory, report, log, attempt, stage="initial"):
    source = directory / "probe.metal"
    source.write_text("#include <metal_stdlib>\nusing namespace metal;\n"
                      "kernel void probe(device uint *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = i; }\n")
    platforms = {}
    for platform, target in PLATFORMS.items():
        air, library = directory / (platform + ".air"), directory / (platform + ".metallib")
        air.unlink(missing_ok=True)
        library.unlink(missing_ok=True)
        sdk = run(["xcrun", "--sdk", platform, "--show-sdk-path"], report, log)
        if sdk["exitStatus"] != 0 or not sdk["stdout"].strip():
            platforms[platform] = False
            continue
        compile_result = run(["xcrun", "--sdk", platform, "metal", "-c", "-target", target,
                              "-isysroot", sdk["stdout"].strip(), str(source), "-o", str(air)], report, log)
        linked = False
        if compile_result["exitStatus"] == 0 and air.is_file() and air.stat().st_size > 0:
            link_result = run(["xcrun", "--sdk", platform, "metal", "-target", target,
                               "-o", str(library), str(air)], report, log)
            linked = link_result["exitStatus"] == 0 and library.is_file() and library.stat().st_size > 0
        platforms[platform] = linked
    project_checked = all(platforms.values())
    project_passed = project_checked and xcode_project_check(directory, report, log)
    passed = project_checked and project_passed
    report["functionalChecks"].append({"stage": stage, "afterDownloadAttempt": attempt, "platforms": platforms,
                                      "xcodeProjectChecked": project_checked, "xcodeProjectPassed": project_passed,
                                      "passed": passed})
    return passed


def prepare(directory):
    directory = Path(directory).resolve()
    directory.mkdir(parents=True, exist_ok=True)
    log = directory / "preflight.log"
    log.write_text("Selected-Xcode Metal compile and link preflight; no alternative compiler is injected.\n")
    report = {"passed": False, "commands": [], "functionalChecks": [], "downloadAttempts": 0,
              "scope": "Selected Xcode 27.0; real simulator/device Metal compile plus link and Release arm64 simulator shader target"}
    try:
        version = run(["xcodebuild", "-version"], report, log)
        report["selectedXcode"] = version["stdout"].strip()
        if version["exitStatus"] != 0 or "Xcode 27.0" not in version["stdout"].splitlines():
            raise RuntimeError("The selected Xcode must be 27.0")
        run(["xcrun", "-k"], report, log)
        # Listing runtimes lets CoreSimulator settle its pending mounts. Avoid
        # contacting the component catalog on an already functional image.
        run(["xcrun", "simctl", "runtime", "list"], report, log, timeout=60)
        run(["xcrun", "-k"], report, log)
        report["passed"] = functional_check(directory, report, log, 0)
        if not report["passed"]:
            run(["xcodebuild", "-runFirstLaunch", "-checkForNewerComponents"], report, log, timeout=120)
            run(["xcrun", "simctl", "runtime", "list"], report, log, timeout=60)
            run(["xcrun", "-k"], report, log)
            report["passed"] = functional_check(directory, report, log, 0, "afterFirstLaunch")
        if not report["passed"]:
            run(["xcodebuild", "-showComponent", "MetalToolchain"], report, log, timeout=60)
            run(["xcrun", "--find", "metal"], report, log)
            for attempt in range(1, 4):
                report["downloadAttempts"] = attempt
                run(["xcodebuild", "-downloadComponent", "MetalToolchain"], report, log, timeout=120)
                run(["xcrun", "simctl", "runtime", "list"], report, log, timeout=60)
                run(["xcrun", "-k"], report, log)
                # A failed download may still have installed/mounted a working
                # component. Conversely, download exit zero is not proof of one.
                report["passed"] = functional_check(directory, report, log, attempt, "afterDownload")
                if report["passed"]:
                    break
                if attempt < 3:
                    time.sleep((5, 15)[attempt - 1])
        if not report["passed"]:
            report["error"] = ("Selected Xcode could not compile and link both iOS SDK probes "
                               "and the Release arm64 simulator shader library")
    except (OSError, RuntimeError) as error:
        report["error"] = str(error)
    finally:
        (directory / "summary.json").write_text(json.dumps(report, indent=2) + "\n")
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, nargs="?", default=Path("build/metal-preflight"))
    args = parser.parse_args()
    report = prepare(args.output)
    print(json.dumps({"passed": report["passed"], "downloadAttempts": report["downloadAttempts"],
                      "error": report.get("error"), "log": str(args.output / "preflight.log")}))
    if not report["passed"]:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
