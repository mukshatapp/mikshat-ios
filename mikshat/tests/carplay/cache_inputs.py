#!/usr/bin/env python3
"""Reuse compatible Xcode build inputs; cached output is never test evidence."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import time


ROOT = Path(__file__).resolve().parents[3]
DEFAULT_DERIVED_DATA = Path("build/SearchDerivedData")
MANIFEST_NAME = "mikshat-input-mtimes.json"
MANIFEST = DEFAULT_DERIVED_DATA / MANIFEST_NAME
INPUT_ROOTS = ("iphone", "libs", "xcode", "data", "3party", "private")
SCHEMA_VERSION = 2


def contained_path(root, path, *, build_output=False):
    """Validate before resolving so a cache cannot redirect deletion or utime."""
    root = root.resolve()
    path = Path(path)
    if ".." in path.parts:
        raise ValueError("Parent traversal is not allowed")
    if path.is_absolute():
        try:
            relative = path.relative_to(root)
        except ValueError as error:
            raise ValueError("Path must be contained in the repository") from error
    else:
        relative = path
    if not relative.parts:
        raise ValueError("The repository itself is not a cache or input path")
    if build_output:
        if len(relative.parts) < 2 or relative.parts[0] != "build":
            raise ValueError("DerivedData must be a strict descendant of the repository build directory")
    elif relative.parts[0] not in INPUT_ROOTS:
        raise ValueError("Manifest path is outside the known build input roots")
    current = root
    for part in relative.parts:
        current = current / part
        if current.is_symlink():
            raise ValueError("Symlink path components are not allowed")
    return current


def inputs(root=ROOT):
    for relative in INPUT_ROOTS:
        start = root / relative
        if not start.is_dir() or start.is_symlink():
            continue
        for directory, children, files in os.walk(start):
            children[:] = [name for name in children
                           if name not in (".git", "__pycache__", "node_modules")
                           and not (Path(directory) / name).is_symlink()]
            yield Path(directory)
            for name in files:
                path = Path(directory) / name
                if name != ".git" and not path.is_symlink():
                    yield path


def digest(path):
    if path.is_dir():
        names = sorted(child.name for child in path.iterdir() if child.name != ".git")
        return hashlib.sha256("\n".join(names).encode()).hexdigest()
    result = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(block)
    return result.hexdigest()


def tool_output(arguments):
    return subprocess.run(arguments, check=True, text=True, capture_output=True, timeout=30).stdout.strip()


def compatibility(options, root=ROOT):
    workspace = Path(options.workspace)
    if not workspace.is_absolute():
        workspace = root / workspace
    stamp = {
        "xcode": tool_output(["xcodebuild", "-version"]),
        "sdk": options.sdk,
        "sdkVersion": tool_output(["xcrun", "--sdk", options.sdk, "--show-sdk-version"]),
        "sdkBuild": tool_output(["xcrun", "--sdk", options.sdk, "--show-sdk-build-version"]),
        "hostArchitecture": platform.machine(),
        "architecture": options.architecture,
        "configuration": options.configuration,
        "workspace": str(workspace.resolve()),
    }
    if not all(isinstance(value, str) and value.strip() for value in stamp.values()):
        raise ValueError("Every cache compatibility field must have a known value")
    return stamp


def invalidate(directory, root, reason):
    directory = contained_path(root, directory, build_output=True)
    if directory.exists():
        if not directory.is_dir():
            raise ValueError("DerivedData is not a directory")
        shutil.rmtree(directory)
    print(f"Xcode cache miss ({reason}); rebuilding {directory.relative_to(root)}", flush=True)


def load_entries(manifest, stamp, root):
    data = json.loads(manifest.read_text())
    if (not isinstance(data, dict) or data.get("version") != SCHEMA_VERSION
            or data.get("compatibility") != stamp or not isinstance(data.get("entries"), list)):
        raise ValueError("missing or incompatible toolchain/workspace stamp")
    entries = []
    seen = set()
    for item in data["entries"]:
        if (not isinstance(item, dict) or not isinstance(item.get("path"), str)
                or not isinstance(item.get("sha256"), str)
                or not re.fullmatch(r"[0-9a-f]{64}", item["sha256"])
                or type(item.get("mtime_ns")) is not int or not 0 <= item["mtime_ns"] < 2 ** 63):
            raise ValueError("invalid timestamp manifest entry")
        relative = Path(item["path"])
        if relative.is_absolute():
            raise ValueError("Manifest paths must be repository-relative")
        path = contained_path(root, relative)
        if path in seen:
            raise ValueError("duplicate timestamp manifest entry")
        seen.add(path)
        entries.append((path, item))
    return entries


def restore(directory, stamp, root=ROOT):
    directory = contained_path(root, directory, build_output=True)
    manifest = directory / MANIFEST_NAME
    try:
        if manifest.is_symlink():
            raise ValueError("manifest is a symlink")
        entries = load_entries(manifest, stamp, root)
    except (OSError, ValueError, TypeError) as error:
        invalidate(directory, root, str(error))
        return 0
    restored = 0
    # Validate every entry first; malformed manifests must not partially retime inputs.
    for path, item in entries:
        if path.exists() and digest(path) == item["sha256"]:
            os.utime(path, ns=(path.stat().st_atime_ns, item["mtime_ns"]))
            restored += 1
    print(f"Restored timestamps for {restored} unchanged build inputs", flush=True)
    return restored


def record(directory, stamp, root=ROOT):
    directory = contained_path(root, directory, build_output=True)
    entries = []
    for path in inputs(root):
        if path.exists():
            entries.append(dict(path=str(path.relative_to(root)), sha256=digest(path),
                                mtime_ns=path.stat().st_mtime_ns))
    directory.mkdir(parents=True, exist_ok=True)
    manifest = directory / MANIFEST_NAME
    if manifest.is_symlink():
        raise ValueError("Manifest must not be a symlink")
    manifest.write_text(json.dumps({"version": SCHEMA_VERSION, "compatibility": stamp, "entries": entries}))
    print(f"Recorded {len(entries)} build input timestamps (no validation approval)", flush=True)
    return len(entries)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("restore", "record"))
    parser.add_argument("--derived-data", type=Path, default=DEFAULT_DERIVED_DATA)
    parser.add_argument("--workspace", default="xcode/omim.xcworkspace")
    parser.add_argument("--configuration", default="Debug")
    parser.add_argument("--sdk", default="iphonesimulator")
    parser.add_argument("--architecture", default=platform.machine())
    options = parser.parse_args(argv)
    started = time.monotonic()
    try:
        directory = contained_path(ROOT, options.derived_data, build_output=True)
    except ValueError as error:
        parser.error(str(error))
    try:
        stamp = compatibility(options)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        if options.mode == "restore":
            invalidate(directory, ROOT, f"toolchain unavailable: {error}")
        else:
            manifest = directory / MANIFEST_NAME
            if manifest.exists() or manifest.is_symlink():
                manifest.unlink()
            print(f"Skipped cache timestamp recording: toolchain unavailable: {error}", flush=True)
    else:
        {"restore": restore, "record": record}[options.mode](directory, stamp)
    print(f"Xcode cache {options.mode} elapsed: {time.monotonic() - started:.2f}s", flush=True)


if __name__ == "__main__":
    main()
