#!/usr/bin/env python3
"""Opt-in live Google verification using the normal Release simulator app.

Only whitelisted screenshots and validated JSON are exported. Raw Xcode output
is consumed in memory; the owned temporary products/results are removed.
"""

import argparse
from collections import Counter, deque
from copy import deepcopy
import json
import math
import os
from pathlib import Path
import plistlib
import re
import selectors
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from urllib.parse import quote, quote_plus

from evidence import MAX_BYTES, _decode, verify_triplet

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "mikshat/tests/update-native"))
from simulator_boot import _terminate_owned_group, create_booted_simulator

BUNDLE = "com.mikshat.maps"
RUNNER_BUNDLE = "com.mikshat.maps.simulator-setup-uitests.xctrunner"
CLASS = "MikshatLiveGoogleTests"
CASE = "testGoogleImageryChangesAndRestoresActualMetalMapPixels"
FULL_CASE = CLASS + "." + CASE
MARKER = "MIKSHAT_LIVE_GOOGLE_OPEN_MAP"
IMAGES = ("google-before.png", "google-enabled.png", "google-disabled.png")
FAILURE_IMAGE = "google-failure.png"
FAILURE_METADATA = "native-failure.json"
FAILURE_PHASES = {"application-foreground", "map-layers-ready", "map-renderer-ready", "baseline-camera",
                  "baseline-pixels-stable", "google-enable-menu-action", "google-enabled-metadata",
                  "google-enabled-pixels", "google-disable-menu-action", "google-disabled-metadata",
                  "google-disabled-pixels"}
FIELDS = {"bundleIdentifier", "language", "testRendererDisabled", "rendererReady", "metalLayer", "windowAttached",
          "enabled", "tilesEnabled", "attributionCoversViewport", "logoVisible", "copyrightPresent", "copyrightEmpty",
          "viewport", "nativeZoom"}
CASE_EVENT = re.compile(r"Test Case ['\"]-\[([A-Za-z0-9_.]+) (test\w+)\]['\"] (started|passed|failed|skipped)\b")
NATIVE_SCOPE = "Actual Release app, live Google controller and active Metal simulator screen pixels; not a physical iPhone"
MAX_LINE = 64 * 1024


def metal_preflight_evidence(path):
    """Keep recovery outcomes without exporting raw commands, paths or streams."""
    try:
        if path.stat().st_size > 4 * 1024 * 1024:
            return {"reportAvailable": False}
        value = json.loads(path.read_text())
        checks = [{"stage": row["stage"],
                   **{key: row.get(key) is True for key in ("passed", "xcodeProjectChecked", "xcodeProjectPassed")}}
                  for row in value.get("functionalChecks", []) if isinstance(row, dict)
                  and row.get("stage") in ("initial", "afterFirstLaunch", "afterDownload")]
        attempts = value.get("downloadAttempts")
        return {"reportAvailable": True, "passed": value.get("passed") is True,
                "downloadAttempts": attempts if type(attempts) is int and 0 <= attempts <= 3 else None,
                "checks": checks,
                "downloadExitStatuses": [row.get("exitStatus") if type(row.get("exitStatus")) is int else None
                                         for row in value.get("commands", []) if isinstance(row, dict)
                                         and row.get("command", [])[:2] == ["xcodebuild", "-downloadComponent"]],
                "xcodeBuildOutcomes": [{"exitStatus": row.get("exitStatus") if type(row.get("exitStatus")) is int else None,
                                         "timedOut": row.get("timedOut") is True, "cancelled": row.get("cancelled") is True}
                                        for row in value.get("commands", []) if isinstance(row, dict)
                                        and row.get("command", [])[:2] == ["xcodebuild", "build"]]}
    except (OSError, ValueError, TypeError, AttributeError):
        return {"reportAvailable": False}



def patch_plan(plan, head, language):
    if re.fullmatch(r"[a-f0-9]{40}", head) is None or language not in ("ar", "en"):
        raise ValueError("Invalid exact-source live-test configuration")
    result, count = deepcopy(plan), 0

    def visit(value):
        nonlocal count
        if isinstance(value, dict):
            if value.get("BlueprintName") == "MikshatSimulatorSetupUITests":
                environment = value.setdefault("EnvironmentVariables", {})
                if not isinstance(environment, dict):
                    raise ValueError("Unexpected UI-test environment format")
                environment.update(MIKSHAT_LIVE_GOOGLE_OPT_IN="1", MIKSHAT_LIVE_SOURCE_HEAD=head,
                                   MIKSHAT_LIVE_LANGUAGE=language)
                count += 1
            for child in value.values():
                visit(child)
        elif isinstance(value, list):
            for child in value:
                visit(child)

    visit(result)
    if count != 1:
        raise ValueError("Expected exactly one live UI-test target")
    return result


def validate_manifest(value, head, language):
    expected = {"schemaVersion", "sourceHead", "case", "completed", "language", "runtimeVersion", "deviceModel", "phases", "scope"}
    if (not isinstance(value, dict) or set(value) != expected or value.get("schemaVersion") != 1
            or value.get("sourceHead") != head or value.get("case") != FULL_CASE or value.get("completed") is not True
            or value.get("language") != language or value.get("runtimeVersion") != "27.0"
            or value.get("deviceModel") != "iPhone" or value.get("scope") != NATIVE_SCOPE):
        raise ValueError("Native live-service manifest is incomplete or mismatched")
    phases = value.get("phases")
    if not isinstance(phases, list) or len(phases) != 3:
        raise ValueError("Three actual native capture phases are required")
    camera = None
    for index, (phase, image) in enumerate(zip(("before", "enabled", "disabled"), IMAGES)):
        entry = phases[index]
        if (not isinstance(entry, dict) or set(entry) != {"phase", "file", "capturedAt", "state"}
                or entry.get("phase") != phase or entry.get("file") != image
                or type(entry.get("capturedAt")) not in (int, float) or not math.isfinite(entry["capturedAt"])):
            raise ValueError("Native capture phases are invalid")
        state = entry.get("state")
        if not isinstance(state, dict) or set(state) != FIELDS:
            raise ValueError("Unexpected native state fields")
        if state.get("bundleIdentifier") != BUNDLE or state.get("language") != language or state.get("testRendererDisabled") is not False:
            raise ValueError("Native app identity or renderer mode is incorrect")
        for key in ("rendererReady", "metalLayer", "windowAttached"):
            if state.get(key) is not True:
                raise ValueError("Active native Metal state is required")
        enabled = phase == "enabled"
        for key in ("enabled", "tilesEnabled", "attributionCoversViewport", "logoVisible", "copyrightPresent"):
            if state.get(key) is not enabled:
                raise ValueError("Live imagery/attribution state is incorrect")
        if not isinstance(state.get("copyrightEmpty"), bool):
            raise ValueError("Copyright state must be explicit")
        bounds, zoom = state.get("viewport"), state.get("nativeZoom")
        if (not isinstance(bounds, list) or len(bounds) != 4
                or not all(type(v) in (int, float) and math.isfinite(v) for v in bounds)
                or type(zoom) not in (int, float) or not math.isfinite(zoom) or abs(zoom - 17) > 0.05
                or not bounds[0] <= 24.7136 <= bounds[2] or not bounds[1] <= 46.6753 <= bounds[3]):
            raise ValueError("The known Saudi viewport was not reached")
        current = [*bounds, zoom]
        if camera is not None and any(abs(a - b) > 0.0000001 for a, b in zip(camera, current)):
            raise ValueError("Map camera changed between image phases")
        camera = current
    if not phases[0]["capturedAt"] < phases[1]["capturedAt"] < phases[2]["capturedAt"]:
        raise ValueError("Capture timestamps are not ordered")
    return value



def redact_diagnostic(line, environment=None):
    if not re.search(r": error:|(?:^|\s)error:|XCTAssert|failed -", line):
        return None
    environment = os.environ if environment is None else environment
    for name in ("MIKSHAT_GOOGLE_IOS_API_KEY", "GOOGLE_API_KEY", "COPERNICUS_CLIENT_ID",
                 "COPERNICUS_CLIENT_SECRET", "CM_API_TOKEN"):
        value = environment.get(name)
        if value:
            for form in {value, quote(value, safe=""), quote_plus(value, safe="")}:
                line = re.sub(re.escape(form), "[REDACTED]", line, flags=re.I)
    line = re.sub(r"https?://[^\s<>\"']+", "[URL]", line, flags=re.I)
    line = re.sub(r"(?i)\bbearer\s+\S+", "Bearer [REDACTED]", line)
    line = re.sub(r"(?i)([\"']?(?:access_token|token|session|key|client_secret)[\"']?\s*[:=]\s*)[^,\s}]+",
                  r"\1[REDACTED]", line)
    paths = []
    def protect_known_path(match):
        name = Path(match.group()).name
        location = re.search(r"(?::\d+){1,2}:?$", name)
        suffix = location.group() if location else ""
        name = name[:-len(suffix)] if suffix else name
        if name.startswith(".mikshat-services-"):
            name = ".mikshat-services-[RANDOM]"
        elif name.endswith(".pyc"):
            name = "[PYTHON-BYTECODE]"
        elif name not in {"MikshatServiceConfiguration", "MikshatServiceConfiguration.plist",
                          "MikshatServiceConfiguration.tmp.plist", "prepare_service_configuration.py", "__pycache__"}:
            return match.group()
        paths.append("[PATH]/" + name + suffix)
        return "[FILEPATH" + str(len(paths) - 1) + "]"
    line = re.sub(r"/(?:Users|Applications|private|var|tmp|workspace)/[^\s<>\"']+", protect_known_path, line)
    line = re.sub(r"[A-Za-z0-9_./+\-=]{32,}", "[TOKEN]", line)
    for index, path in enumerate(paths):
        line = line.replace("[FILEPATH" + str(index) + "]", path)
    return line[:1024]


def _execute(args, timeout, consume, *, stderr=subprocess.DEVNULL):
    process = subprocess.Popen(args, cwd=ROOT, stdout=subprocess.PIPE, stderr=stderr,
                               start_new_session=True, bufsize=0)
    deadline, exited_at = time.monotonic() + timeout, None
    selector = selectors.DefaultSelector()
    selector.register(process.stdout, selectors.EVENT_READ)
    try:
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise subprocess.TimeoutExpired(args, timeout)
            if selector.select(min(0.2, remaining)):
                data = os.read(process.stdout.fileno(), MAX_LINE)
                if not data:
                    return process.wait(timeout=max(0.001, deadline - time.monotonic())), False
                consume(data)
            elif process.poll() is not None:
                exited_at = exited_at or time.monotonic()
                if time.monotonic() - exited_at > 2:
                    _terminate_owned_group(process)
                    return process.returncode, True
    except BaseException:
        _terminate_owned_group(process)
        raise
    finally:
        selector.close()
        process.stdout.close()


def read_output(args, maximum=2 * 1024 * 1024, timeout=15):
    result = bytearray()
    def consume(data):
        if len(result) + len(data) > maximum:
            raise ValueError("Metadata output exceeds its bound")
        result.extend(data)
    code, incomplete = _execute(args, timeout, consume)
    if code != 0 or incomplete:
        raise RuntimeError("Bounded metadata command failed")
    return bytes(result)


class Commands:
    def __init__(self, summary):
        self.summary = summary
        self.deadline = time.monotonic() + 4500
        self.events = Counter()
        self.open_requests = 0
        self.open_succeeded = False
        self.diagnostics = deque(maxlen=20)

    def budget(self, timeout):
        result = min(timeout, self.deadline - time.monotonic() - 120)
        if result <= 0:
            raise RuntimeError("Overall live-test budget exhausted")
        return result

    def record_line(self, line, on_map=None, *, stage=None):
        diagnostic = redact_diagnostic(line)
        if diagnostic:
            prefix = "[" + stage + "] " if stage else ""
            self.diagnostics.append((prefix + diagnostic)[:1024])
        if on_map is None:
            return
        for match in CASE_EVENT.finditer(line):
            name = CLASS if match[1].rsplit(".", 1)[-1] == CLASS else "unexpected"
            case = CASE if match[2] == CASE else "unexpected"
            self.events[(name, case, match[3])] += 1
        if line == MARKER:
            self.open_requests += 1
            if self.open_requests == 1:
                self.open_succeeded = on_map() is True

    def native_passed(self):
        return (self.events == Counter({(CLASS, CASE, "started"): 1, (CLASS, CASE, "passed"): 1})
                and self.open_requests == 1 and self.open_succeeded)

    def run(self, stage, args, timeout, *, on_map=None, check=True):
        limit, started = self.budget(timeout), time.monotonic()
        row = {"stage": stage, "timedOut": False}
        print(json.dumps({"stage": stage, "state": "started"}), flush=True)
        buffer, discarding = bytearray(), False
        def consume(data):
            nonlocal buffer, discarding
            parts = data.split(b"\n")
            for index, part in enumerate(parts):
                if not discarding:
                    if len(buffer) + len(part) > MAX_LINE:
                        row["overlongOutput"] = True
                        buffer.clear()
                        discarding = True
                    else:
                        buffer.extend(part)
                if index < len(parts) - 1:
                    if not discarding:
                        self.record_line(buffer.decode(errors="replace").strip(), on_map, stage=stage)
                    buffer.clear()
                    discarding = False
        code = None
        try:
            code, incomplete = _execute(args, limit, consume, stderr=subprocess.STDOUT)
            if buffer and not discarding:
                self.record_line(buffer.decode(errors="replace").strip(), on_map, stage=stage)
            if incomplete:
                row["readerIncomplete"] = True
        except subprocess.TimeoutExpired:
            row["timedOut"] = True
            code = -1
        except KeyboardInterrupt:
            row["cancelled"] = True
            raise
        except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
            row["errorType"] = type(error).__name__
        finally:
            row.update(exitStatus=code, elapsedSeconds=round(time.monotonic() - started, 3))
            self.summary["stages"].append(row)
            print(json.dumps(row), flush=True)
        valid = (code == 0 and not any(row.get(k) for k in ("readerIncomplete", "errorType"))
                 and not (on_map is not None and row.get("overlongOutput")))
        if check and not valid:
            raise RuntimeError("Live verification stage failed: " + stage)
        return code if valid else -1


def validate_environment(environment):
    if environment.get("MIKSHAT_LIVE_GOOGLE_OPT_IN") != "1":
        raise ValueError("Explicit live-service opt-in is required")
    key = environment.get("MIKSHAT_GOOGLE_IOS_API_KEY")
    if not isinstance(key, str) or not key.strip():
        raise ValueError("Dedicated mobile key is required")


def source_identity(environment):
    head = read_output(["git", "rev-parse", "HEAD"], maximum=128).decode().strip()
    if re.fullmatch(r"[a-f0-9]{40}", head) is None or environment.get("CM_COMMIT") != head:
        raise ValueError("Codemagic commit must match the exact checkout")
    if read_output(["git", "status", "--porcelain", "--untracked-files=normal"]).strip():
        raise ValueError("A clean checkout is required at entry")
    return head


def built_products(derived, head, language, environment):
    products, plans = derived / "Build/Products", []
    for path in products.glob("*.xctestrun"):
        if path.stat().st_size > 2 * 1024 * 1024:
            raise ValueError("Oversized test plan")
        try:
            plans.append(patch_plan(plistlib.loads(path.read_bytes()), head, language))
        except ValueError:
            continue
    if len(plans) != 1:
        raise ValueError("Expected one built live UI-test plan")
    target = products / "MikshatLiveGoogle.xctestrun"
    target.write_bytes(plistlib.dumps(plans[0]))
    apps = [app for app in (products / "Release-iphonesimulator").glob("*.app")
            if plistlib.loads((app / "Info.plist").read_bytes()).get("CFBundleIdentifier") == BUNDLE]
    if len(apps) != 1:
        raise ValueError("Expected exactly one normal Release app")
    resource = apps[0] / "MikshatServiceConfiguration.plist"
    if resource.stat().st_size > 64 * 1024:
        raise ValueError("Oversized mobile configuration")
    config = plistlib.loads(resource.read_bytes())
    if (not isinstance(config, dict) or set(config) != {"MikshatGoogleMapsAPIKey"}
            or config["MikshatGoogleMapsAPIKey"] != environment["MIKSHAT_GOOGLE_IOS_API_KEY"].strip()):
        raise ValueError("Release configuration must match only the dedicated mobile key")
    return apps[0], target


def validate_failure_manifest(value, head, language, started, ended):
    expected = {"schemaVersion", "sourceHead", "case", "language", "runtimeVersion", "deviceModel",
                "completed", "phase", "capturedAt", "file", "state"}
    if (not isinstance(head, str) or re.fullmatch(r"[a-f0-9]{40}", head) is None or language not in ("ar", "en")
            or not isinstance(value, dict) or set(value) != expected
            or type(value.get("schemaVersion")) is not int or value.get("schemaVersion") != 1
            or value.get("sourceHead") != head or value.get("case") != FULL_CASE
            or value.get("language") != language or value.get("runtimeVersion") != "27.0"
            or value.get("deviceModel") != "iPhone" or value.get("completed") is not False
            or not isinstance(value.get("phase"), str) or value.get("phase") not in FAILURE_PHASES
            or value.get("file") != FAILURE_IMAGE):
        raise ValueError("Failure evidence identity or schema is invalid")
    dates = (started, ended, value.get("capturedAt"))
    if (not all(type(date) in (int, float) and math.isfinite(date) for date in dates)
            or ended < started or not started - 5 <= value["capturedAt"] <= ended + 5):
        raise ValueError("Failure capture does not belong to this test execution")
    state = value.get("state")
    if state is not None:
        if (not isinstance(state, dict) or set(state) != FIELDS or state.get("bundleIdentifier") != BUNDLE
                or state.get("language") not in ("", "ar", "en")):
            raise ValueError("Failure state fields or identity are invalid")
        booleans = FIELDS - {"bundleIdentifier", "language", "viewport", "nativeZoom"}
        if not all(type(state[key]) is bool for key in booleans):
            raise ValueError("Failure state flags must be booleans")
        bounds, zoom = state.get("viewport"), state.get("nativeZoom")
        if (not isinstance(bounds, list) or len(bounds) not in (0, 4)
                or not all(type(item) in (int, float) and math.isfinite(item) and -180 <= item <= 180 for item in bounds)
                or type(zoom) not in (int, float) or not math.isfinite(zoom) or not 0 <= zoom <= 30):
            raise ValueError("Failure viewport or zoom is invalid")
    return value


def _read_failure_file(path, maximum):
    if path.is_symlink():
        raise ValueError("Diagnostic files must be regular files")
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    with os.fdopen(os.open(path, flags), "rb") as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_size > maximum:
            raise ValueError("Diagnostic file exceeds its bounds")
        data = stream.read(maximum + 1)
    if len(data) > maximum:
        raise ValueError("Diagnostic file exceeds its bounds")
    return data


def collect_failure_evidence(container, output, head, language, started, ended):
    """Optional diagnostics only; these files never satisfy native/pixel success."""
    created = []
    try:
        if container.is_symlink() or not container.is_dir() or output.is_symlink():
            raise ValueError("Diagnostic directories must not be symbolic links")
        # Canonicalize the trusted simctl container first, allowing macOS aliases
        # such as /var -> /private/var above it. Neither fixed component below
        # that anchor may redirect evidence outside (or elsewhere within) it.
        anchor = container.resolve(strict=True)
        directory = anchor
        for component in ("Documents", "MikshatLiveGoogleEvidence"):
            directory /= component
            if directory.is_symlink() or (directory.exists() and not directory.is_dir()):
                raise ValueError("Diagnostic path components must be real directories")
        if directory.resolve(strict=False) != anchor / "Documents/MikshatLiveGoogleEvidence":
            raise ValueError("Diagnostic directory escaped its container anchor")
        metadata = directory / FAILURE_METADATA
        if not metadata.exists() and not metadata.is_symlink():
            return {"available": False, "status": "absent"}

        def unique_object(pairs):
            result = {}
            for key, item in pairs:
                if key in result:
                    raise ValueError("Duplicate diagnostic field")
                result[key] = item
            return result

        value = json.loads(_read_failure_file(metadata, 64 * 1024), object_pairs_hook=unique_object,
                           parse_constant=lambda _: (_ for _ in ()).throw(ValueError()))
        native = validate_failure_manifest(value, head, language, started, ended)
        image = _read_failure_file(directory / FAILURE_IMAGE, MAX_BYTES)
        # Decode the same bounded bytes that will be exported, not a second
        # mutable read of the simulator's file. This is a real capture copy.
        with tempfile.TemporaryDirectory(prefix="failure-validation-", dir=output) as temporary:
            snapshot = Path(temporary) / FAILURE_IMAGE
            snapshot.write_bytes(image)
            (width, height), _ = _decode(snapshot)
        destinations = (output / FAILURE_IMAGE, output / FAILURE_METADATA)
        if any(path.exists() or path.is_symlink() for path in destinations):
            raise ValueError("Diagnostic outputs must be new")
        for destination, data in zip(destinations, (image, (json.dumps(native, indent=2) + "\n").encode())):
            with destination.open("xb") as stream:
                created.append(destination)
                stream.write(data)
        return {"available": True, "diagnosticOnly": True, "phase": native["phase"],
                "file": FAILURE_IMAGE, "metadata": FAILURE_METADATA, "width": width, "height": height}
    except (OSError, ValueError, TypeError, OverflowError, RecursionError):
        for path in created:
            try:
                path.unlink(missing_ok=True)
            except OSError:
                pass
        # Preserve the original test/manifest failure, without exporting raw
        # exception text, unvalidated metadata or unvalidated image bytes.
        return {"available": False, "status": "invalid"}


def collect_evidence(directory, output, head, language, started, ended):
    metadata = directory / "manifest.json"
    if metadata.is_symlink() or metadata.stat().st_size > 64 * 1024:
        raise ValueError("Missing or oversized native manifest")
    value = json.loads(metadata.read_bytes(), parse_constant=lambda _: (_ for _ in ()).throw(ValueError()))
    native = validate_manifest(value, head, language)
    if any(not started - 5 <= row["capturedAt"] <= ended + 5 for row in native["phases"]):
        raise ValueError("Captures do not belong to this execution")
    for name in IMAGES:
        source = directory / name
        if source.is_symlink() or source.stat().st_size > MAX_BYTES:
            raise ValueError("Missing or oversized screenshot")
        _decode(source)
    pixels = verify_triplet(*(directory / name for name in IMAGES))
    for name in IMAGES:
        shutil.copyfile(directory / name, output / name)
    (output / "native-manifest.json").write_text(json.dumps(native, indent=2) + "\n")
    return pixels


def cleanup_command(args, timeout):
    process = subprocess.Popen(args, cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    try:
        return process.wait(timeout=timeout) == 0
    except subprocess.TimeoutExpired:
        _terminate_owned_group(process)
        return False


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--language", choices=("ar", "en"), default="ar")
    options = parser.parse_args(argv)
    output = options.output_dir.resolve()
    output.mkdir(parents=True, exist_ok=True)
    summary = {"schemaVersion": 1, "passed": False, "sourceHead": None, "language": options.language,
               "scope": "Normal Release app and active Metal simulator pixels; not a physical iPhone",
               "stages": [], "cleanupErrors": []}
    commands, work, udid = Commands(summary), None, None
    started = time.monotonic()
    try:
        if any(output.iterdir()):
            raise ValueError("Evidence output must be empty at entry")
        validate_environment(os.environ)
        head = source_identity(os.environ)
        summary["sourceHead"] = head
        scratch = ROOT / "build"
        scratch.mkdir(exist_ok=True)
        work = Path(tempfile.mkdtemp(prefix="live-google-private-", dir=scratch))
        commands.run("mobile-configuration", [sys.executable, "mikshat/prepare_service_configuration.py", "--check-only", "--require-google"], 30)
        commands.run("pinned-dependencies", ["git", "submodule", "update", "--init", "--recursive", "--depth", "1", "--jobs", "8"], 900)
        commands.run("prepare-branding", [sys.executable, "mikshat/prepare_branding.py"], 180)
        commands.run("prepare-satellite", [sys.executable, "mikshat/prepare_satellite.py"], 180)
        try:
            commands.run("metal-preflight", [sys.executable, "mikshat/tests/update-native/prepare_metal.py", str(work / "metal")], 420)
        finally:
            summary["metalPreflight"] = metal_preflight_evidence(work / "metal/summary.json")
        derived = work / "DerivedData"
        commands.run("build-release-for-testing", ["xcodebuild", "build-for-testing", "-workspace", "xcode/omim.xcworkspace",
                     "-scheme", "MikshatLiveGoogle", "-configuration", "Release", "-sdk", "iphonesimulator",
                     "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", str(derived),
                     "ARCHS=arm64", "EXCLUDED_ARCHS=x86_64", "ONLY_ACTIVE_ARCH=YES",
                     "CODE_SIGNING_REQUIRED=NO", "CODE_SIGNING_ALLOWED=NO"], 2400)
        app, plan = built_products(derived, head, options.language, os.environ)
        summary["packagedMobileKeyMatches"] = True
        runtimes = json.loads(read_output(["xcrun", "simctl", "list", "--json", "runtimes"]))
        matching = [row for row in runtimes["runtimes"] if row.get("isAvailable") is True
                    and row.get("version") == "27.0" and "iOS" in row.get("identifier", "")]
        if len(matching) != 1:
            raise ValueError("Exactly iOS27.0 runtime is required")
        summary["runtime"] = {"identifier": matching[0]["identifier"], "version": "27.0"}
        device = "com.apple.CoreSimulator.SimDeviceType.iPhone-16"
        summary["device"] = device
        startup_limit = min(300, commands.deadline - time.monotonic() - 120)
        if startup_limit <= 20:
            raise RuntimeError("Insufficient startup budget")
        udid = create_booted_simulator("Mikshat live Google", device, matching[0]["identifier"], work / "simulator-boot",
                                      boot_timeout=120, total_timeout=startup_limit, command_timeout=15,
                                      diagnostic_timeout=5, cleanup_timeout=10)
        commands.run("install-release-app", ["xcrun", "simctl", "install", udid, str(app)], 60)
        commands.run("grant-location", ["xcrun", "simctl", "privacy", udid, "grant", "location", BUNDLE], 15)
        commands.run("set-saudi-location", ["xcrun", "simctl", "location", udid, "set", "24.7136,46.6753"], 15)
        def open_map():
            read_output(["xcrun", "simctl", "openurl", udid, "om://map?ll=24.7136,46.6753&z=17&n=Riyadh"], maximum=64 * 1024)
            return True
        test_started = time.time()
        status = commands.run("actual-live-ui-test", ["xcodebuild", "test-without-building", "-xctestrun", str(plan),
                              "-destination", "id=" + udid, "-destination-timeout", "60", "-parallel-testing-enabled", "NO",
                              "-maximum-concurrent-test-simulator-destinations", "1", "-collect-test-diagnostics", "never",
                              "-resultBundlePath", str(work / "LiveGoogle.xcresult"), "-test-timeouts-enabled", "YES",
                              "-default-test-execution-time-allowance", "300", "-maximum-test-execution-time-allowance", "300",
                              "-only-testing:MikshatSimulatorSetupUITests/" + CLASS + "/" + CASE,
                              "CODE_SIGNING_REQUIRED=NO", "CODE_SIGNING_ALLOWED=NO"], 600, on_map=open_map, check=False)
        test_ended = time.time()
        summary["nativeCasePassed"] = status == 0 and commands.native_passed()
        summary["deepLinkOpenedOnce"] = commands.open_requests == 1 and commands.open_succeeded
        container = Path(read_output(["xcrun", "simctl", "get_app_container", udid, RUNNER_BUNDLE, "data"], maximum=64 * 1024).decode().strip())
        if not container.is_dir():
            raise ValueError("Live UI-test container is unavailable")
        summary["failureEvidence"] = collect_failure_evidence(container, output, head,
                                                              options.language, test_started, test_ended)
        summary["pixels"] = collect_evidence(container / "Documents/MikshatLiveGoogleEvidence", output, head,
                                             options.language, test_started, test_ended)
        summary["passed"] = summary["nativeCasePassed"] and summary["pixels"]["passed"]
    except (OSError, ValueError, RuntimeError, KeyError, subprocess.SubprocessError, KeyboardInterrupt) as error:
        summary["failureType"] = type(error).__name__
    finally:
        if udid:
            for operation in ("shutdown", "delete"):
                try:
                    if not cleanup_command(["xcrun", "simctl", operation, udid], 20):
                        summary["cleanupErrors"].append("simulator-" + operation)
                except OSError:
                    summary["cleanupErrors"].append("simulator-" + operation)
        if work:
            try:
                if not cleanup_command([sys.executable, "-c", "import shutil,sys; shutil.rmtree(sys.argv[1])", str(work)], 60):
                    summary["cleanupErrors"].append("private-products-removal")
            except OSError:
                summary["cleanupErrors"].append("private-products-removal")
        if summary["cleanupErrors"]:
            summary["passed"] = False
        summary["diagnostics"] = list(commands.diagnostics)
        summary["nativeEvents"] = [{"class": a, "case": b, "event": c, "count": n} for (a, b, c), n in sorted(commands.events.items())]
        summary["elapsedSeconds"] = round(time.monotonic() - started, 3)
        (output / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
        print(json.dumps({"passed": summary["passed"], "sourceHead": summary["sourceHead"],
                          "failureType": summary.get("failureType"), "cleanupErrors": summary["cleanupErrors"]}), flush=True)
    return 0 if summary["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
