import argparse
from contextlib import redirect_stdout
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch


SPEC = importlib.util.spec_from_file_location(
    "cache_inputs", Path(__file__).resolve().parents[1] / "carplay/cache_inputs.py")
CACHE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CACHE)


class CacheInputsTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.directory = self.root / "build/DebugSimulator"
        self.directory.mkdir(parents=True)
        self.object = self.directory / "compiled.o"
        self.object.write_bytes(b"compiled output")
        self.source = self.root / "iphone/Source.swift"
        self.source.parent.mkdir()
        self.source.write_text("original source")
        self.saved_time = 1_700_000_000_123_456_789
        os.utime(self.source, ns=(self.saved_time, self.saved_time))
        self.options = argparse.Namespace(
            sdk="iphonesimulator", architecture="arm64", configuration="Debug",
            workspace="xcode/omim.xcworkspace")
        with patch.object(CACHE, "tool_output", side_effect=["Xcode 27.0\nBuild version 18A123", "27.0", "24A1"]), \
                patch.object(CACHE.platform, "machine", return_value="arm64"):
            self.stamp = CACHE.compatibility(self.options, self.root)

    def record(self):
        with redirect_stdout(io.StringIO()):
            CACHE.record(self.directory, self.stamp, self.root)

    def restore(self, stamp=None):
        with redirect_stdout(io.StringIO()):
            return CACHE.restore(self.directory, stamp or self.stamp, self.root)

    def rewrite_manifest(self, transform):
        manifest = self.directory / CACHE.MANIFEST_NAME
        data = json.loads(manifest.read_text())
        transform(data)
        manifest.write_text(json.dumps(data))

    def test_unchanged_content_restores_nanosecond_mtime_and_preserves_cached_objects(self):
        self.record()
        os.utime(self.source, ns=(self.saved_time + 100, self.saved_time + 100))
        self.assertGreater(self.restore(), 0)
        self.assertEqual(self.source.stat().st_mtime_ns, self.saved_time)
        self.assertEqual(self.object.read_bytes(), b"compiled output")

    def test_changed_file_never_receives_cached_timestamp_even_at_the_same_size(self):
        self.record()
        self.source.write_text("modified source")
        changed_time = self.saved_time + 1_000_000_000
        os.utime(self.source, ns=(changed_time, changed_time))
        self.restore()
        self.assertEqual(self.source.stat().st_mtime_ns, changed_time)
        self.assertEqual(self.source.read_text(), "modified source")

    def test_new_deleted_and_directory_membership_inputs_are_not_forged(self):
        self.record()
        self.source.unlink()
        added = self.source.with_name("New.swift")
        added.write_text("new file")
        directory_time = self.saved_time + 2_000_000_000
        os.utime(self.source.parent, ns=(directory_time, directory_time))
        added_time = added.stat().st_mtime_ns
        self.restore()
        self.assertFalse(self.source.exists())
        self.assertEqual(added.stat().st_mtime_ns, added_time)
        self.assertEqual(self.source.parent.stat().st_mtime_ns, directory_time)

    def test_every_compatibility_dimension_causes_a_scoped_cold_rebuild(self):
        other = self.root / "build/ReleaseDevice/keep.o"
        other.parent.mkdir()
        other.write_text("separate cache")
        for field in self.stamp:
            with self.subTest(field=field):
                self.directory.mkdir(exist_ok=True)
                self.object.write_text("old object")
                self.record()
                mismatched = dict(self.stamp, **{field: self.stamp[field] + "-changed"})
                self.assertEqual(self.restore(mismatched), 0)
                self.assertFalse(self.directory.exists())
                self.assertEqual(other.read_text(), "separate cache")
                self.assertEqual(self.source.read_text(), "original source")

    def test_legacy_and_malformed_manifests_are_cache_misses(self):
        for text in ("{", "null", "[]", "{}", '{"version": 2, "entries": []}',
                     json.dumps({"version": 2, "compatibility": self.stamp, "entries": "invalid"})):
            with self.subTest(manifest=text):
                self.directory.mkdir(exist_ok=True)
                (self.directory / CACHE.MANIFEST_NAME).write_text(text)
                self.assertEqual(self.restore(), 0)
                self.assertFalse(self.directory.exists())
                self.assertEqual(self.source.stat().st_mtime_ns, self.saved_time)

    def test_invalid_entries_cannot_partially_restore_input_timestamps(self):
        for bad in ({}, {"path": "iphone/Source.swift", "sha256": "wrong", "mtime_ns": 10},
                    {"path": "iphone/Source.swift", "sha256": CACHE.digest(self.source), "mtime_ns": True},
                    {"path": "iphone/Source.swift", "sha256": CACHE.digest(self.source), "mtime_ns": -1}):
            with self.subTest(entry=bad):
                self.record()
                new_time = self.saved_time + 1000
                os.utime(self.source, ns=(new_time, new_time))
                self.rewrite_manifest(lambda data: data["entries"].append(bad))
                self.assertEqual(self.restore(), 0)
                self.assertEqual(self.source.stat().st_mtime_ns, new_time)
                os.utime(self.source, ns=(self.saved_time, self.saved_time))

    def test_duplicate_entries_invalidate_the_manifest_before_retiming(self):
        self.record()
        self.rewrite_manifest(lambda data: data["entries"].append(data["entries"][-1]))
        self.assertEqual(self.restore(), 0)
        self.assertFalse(self.directory.exists())

    def test_manifest_path_traversal_absolute_and_noninput_paths_are_rejected(self):
        outside = self.root / "outside.txt"
        outside.write_text("do not touch")
        outside_time = outside.stat().st_mtime_ns
        for bad_path in ("../outside.txt", "iphone/../outside.txt", str(outside), "build/other.o", ""):
            with self.subTest(path=bad_path):
                self.record()
                self.rewrite_manifest(lambda data: data["entries"].append(
                    {"path": bad_path, "sha256": CACHE.digest(outside), "mtime_ns": self.saved_time}))
                self.assertEqual(self.restore(), 0)
                self.assertEqual(outside.stat().st_mtime_ns, outside_time)

    def test_manifest_symlink_never_reads_or_writes_the_target(self):
        external = self.root / "external.json"
        external.write_text("private contents")
        manifest = self.directory / CACHE.MANIFEST_NAME
        manifest.symlink_to(external)
        self.assertEqual(self.restore(), 0)
        self.assertEqual(external.read_text(), "private contents")
        self.directory.mkdir()
        manifest.symlink_to(external)
        with self.assertRaises(ValueError):
            self.record()
        self.assertEqual(external.read_text(), "private contents")

    def test_symlinked_source_parents_and_files_cannot_retime_external_targets(self):
        external = self.root / "outside/Source.swift"
        external.parent.mkdir()
        external.write_text("original source")
        original_time = external.stat().st_mtime_ns
        for relative, target in (("iphone/link.swift", external), ("iphone/link", external.parent)):
            link = self.root / relative
            link.symlink_to(target, target_is_directory=target.is_dir())
            self.record()
            path = relative if target.is_file() else relative + "/Source.swift"
            self.rewrite_manifest(lambda data: data["entries"].append(
                {"path": path, "sha256": CACHE.digest(external), "mtime_ns": self.saved_time}))
            self.assertEqual(self.restore(), 0)
            self.assertEqual(external.stat().st_mtime_ns, original_time)
            link.unlink()

    def test_record_does_not_descend_into_symlinked_input_directories(self):
        outside = self.root / "outside"
        outside.mkdir()
        (outside / "secret").write_text("not a build input")
        (self.source.parent / "linked").symlink_to(outside, target_is_directory=True)
        self.record()
        paths = [entry["path"] for entry in json.loads(
            (self.directory / CACHE.MANIFEST_NAME).read_text())["entries"]]
        self.assertNotIn("iphone/linked", paths)
        self.assertNotIn("iphone/linked/secret", paths)

    def test_cache_deletion_rejects_repository_build_root_external_and_parent_traversal(self):
        for unsafe in (self.root, self.root / "build", self.root / "iphone", self.root.parent,
                       Path("build/../iphone"), Path("../build/cache")):
            with self.subTest(path=unsafe), self.assertRaises(ValueError):
                CACHE.invalidate(unsafe, self.root, "incompatible")
            self.assertTrue(self.object.exists())
            self.assertTrue(self.source.exists())

    def test_symlinked_cache_or_parent_is_never_deleted(self):
        outside = self.root / "outside"
        outside.mkdir()
        target = outside / "keep.o"
        target.write_text("preserve")
        link = self.root / "build/linked"
        link.symlink_to(outside, target_is_directory=True)
        for unsafe in (link, link / "nested"):
            with self.subTest(path=unsafe), self.assertRaises(ValueError):
                CACHE.invalidate(unsafe, self.root, "incompatible")
        self.assertEqual(target.read_text(), "preserve")
        self.assertTrue(link.is_symlink())

    def test_nested_symlink_in_cache_is_unlinked_without_following_its_target(self):
        outside = self.root / "outside"
        outside.mkdir()
        target = outside / "keep.o"
        target.write_text("preserve")
        (self.directory / "nested").symlink_to(outside, target_is_directory=True)
        with redirect_stdout(io.StringIO()):
            CACHE.invalidate(self.directory, self.root, "incompatible")
        self.assertEqual(target.read_text(), "preserve")

    def test_toolchain_fingerprint_uses_full_xcode_sdk_and_target_context(self):
        calls = []

        def tool(arguments):
            calls.append(arguments)
            return "Xcode 27.0\nBuild version 18A123" if arguments[0] == "xcodebuild" else "27A1"

        self.options.configuration = "Release"
        self.options.sdk = "iphoneos"
        self.options.architecture = "arm64"
        with patch.object(CACHE, "tool_output", side_effect=tool), \
                patch.object(CACHE.platform, "machine", return_value="x86_64"):
            stamp = CACHE.compatibility(self.options, self.root)
        self.assertEqual(stamp["hostArchitecture"], "x86_64")
        self.assertEqual(stamp["architecture"], "arm64")
        self.assertEqual(stamp["configuration"], "Release")
        self.assertEqual(stamp["workspace"], str(self.root / "xcode/omim.xcworkspace"))
        self.assertEqual(calls, [["xcodebuild", "-version"],
                                 ["xcrun", "--sdk", "iphoneos", "--show-sdk-version"],
                                 ["xcrun", "--sdk", "iphoneos", "--show-sdk-build-version"]])

    def test_toolchain_probe_is_bounded_and_propagates_failure(self):
        with patch.object(CACHE.subprocess, "run", side_effect=subprocess.TimeoutExpired("xcodebuild", 30)) as run:
            with self.assertRaises(subprocess.TimeoutExpired):
                CACHE.compatibility(self.options, self.root)
        self.assertEqual(run.call_args.kwargs["timeout"], 30)
        self.assertTrue(run.call_args.kwargs["check"])

    def test_existing_cli_defaults_and_explicit_device_configuration(self):
        with patch.object(CACHE, "compatibility", return_value=self.stamp) as compatibility, \
                patch.object(CACHE, "restore") as restore, redirect_stdout(io.StringIO()):
            CACHE.main(["restore"])
        self.assertEqual(restore.call_args.args[0], CACHE.ROOT / "build/SearchDerivedData")
        self.assertEqual(compatibility.call_args.args[0].sdk, "iphonesimulator")
        with patch.object(CACHE, "compatibility", return_value=self.stamp) as compatibility, \
                patch.object(CACHE, "record") as record, redirect_stdout(io.StringIO()):
            CACHE.main(["record", "--derived-data", "build/ReleaseDevice", "--configuration", "Release",
                        "--sdk", "iphoneos", "--architecture", "arm64"])
        self.assertEqual(record.call_args.args[0], CACHE.ROOT / "build/ReleaseDevice")
        self.assertEqual(compatibility.call_args.args[0].configuration, "Release")
        self.assertEqual(compatibility.call_args.args[0].sdk, "iphoneos")


if __name__ == "__main__":
    unittest.main()
