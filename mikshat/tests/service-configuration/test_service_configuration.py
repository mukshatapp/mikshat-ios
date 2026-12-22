from contextlib import redirect_stdout
import importlib.util
import io
import json
from pathlib import Path
import plistlib
import stat
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[2] / "prepare_service_configuration.py"
SPEC = importlib.util.spec_from_file_location("service_configuration", SCRIPT)
CONFIG = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CONFIG)


class ServiceConfigurationTests(unittest.TestCase):
    def test_only_explicit_mobile_fields_are_packaged(self):
        environment = {
            CONFIG.GOOGLE_VARIABLE: "fake-mobile-key",
            CONFIG.OBSERVATIONS_VARIABLE: "https://example.test/v1/observations",
            "GOOGLE_API_KEY": "server-key-must-not-be-selected",
            "COPERNICUS_CLIENT_SECRET": "server-oauth-must-not-be-packaged",
        }
        self.assertEqual(CONFIG.configuration(environment, require_google=True, require_observations=True),
                         {CONFIG.GOOGLE_FIELD: "fake-mobile-key",
                          CONFIG.OBSERVATIONS_FIELD: "https://example.test/v1/observations"})

    def test_missing_services_can_be_checked_independently(self):
        self.assertEqual(CONFIG.configuration({}), {})
        for flags in ({"require_google": True}, {"require_observations": True}):
            with self.subTest(flags=flags), self.assertRaises(CONFIG.ConfigurationError):
                CONFIG.configuration({}, **flags)

    def test_invalid_mobile_keys_and_placeholders_are_rejected(self):
        for value in ("$(UNRESOLVED)", "${UNRESOLVED}", "<unresolved-secret>", "fake key", "fake\nkey", 123):
            with self.subTest(value=value), self.assertRaises(CONFIG.ConfigurationError):
                CONFIG.configuration({CONFIG.GOOGLE_VARIABLE: value})

    def test_feed_endpoint_rejects_cleartext_credentials_queries_and_fragments(self):
        for value in ("http://example.test/feed", "https://user:secret@example.test/feed",
                      "https://example.test/feed?token=private", "https://example.test/feed#fragment",
                      "https://example.test:bad/feed", "https://example.test/a b", "https://"):
            with self.subTest(value=value), self.assertRaises(CONFIG.ConfigurationError):
                CONFIG.configuration({CONFIG.OBSERVATIONS_VARIABLE: value})

    def test_output_is_atomic_and_clears_previous_configuration(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "App.app/MikshatServiceConfiguration.plist"
            CONFIG.write_configuration(output, {CONFIG.GOOGLE_FIELD: "fake-mobile-key"})
            self.assertEqual(plistlib.loads(output.read_bytes()), {CONFIG.GOOGLE_FIELD: "fake-mobile-key"})
            self.assertEqual(stat.S_IMODE(output.stat().st_mode), 0o644)
            CONFIG.write_configuration(output, {})
            self.assertEqual(plistlib.loads(output.read_bytes()), {})
            self.assertEqual(list(output.parent.glob(".mikshat-services-*")), [])

    def test_cli_output_and_validation_errors_never_disclose_values(self):
        for key, expected_status in (("fake-private-key", 0), ("fake-private-key ${unresolved}", 1)):
            with self.subTest(expected_status=expected_status):
                stdout = io.StringIO()
                with redirect_stdout(stdout):
                    status = CONFIG.main(["--check-only", "--require-google"],
                                         environment={CONFIG.GOOGLE_VARIABLE: key})
                self.assertEqual(status, expected_status)
                self.assertNotIn("fake-private-key", stdout.getvalue())
                if status == 0:
                    self.assertEqual(json.loads(stdout.getvalue()), {"googleConfigured": True,
                                                                   "observationsConfigured": False})

    def test_declared_scratch_directory_avoids_temporary_files_in_app_bundle(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            output = root / "App.app/MikshatServiceConfiguration.plist"
            scratch = root / "Derived/MikshatServiceConfiguration"
            original = CONFIG.tempfile.NamedTemporaryFile
            from unittest.mock import patch
            with patch.object(CONFIG.tempfile, "NamedTemporaryFile", wraps=original) as temporary:
                CONFIG.write_configuration(output, {CONFIG.GOOGLE_FIELD: "fake-mobile-key"}, scratch)
            self.assertEqual(Path(temporary.call_args.kwargs["dir"]), scratch)
            self.assertEqual(list(scratch.iterdir()), [])
            self.assertEqual({path.name for path in output.parent.iterdir()}, {output.name})
            self.assertEqual(plistlib.loads(output.read_bytes())[CONFIG.GOOGLE_FIELD], "fake-mobile-key")

    def test_check_only_does_not_create_an_output(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "unused.plist"
            with redirect_stdout(io.StringIO()):
                status = CONFIG.main(["--check-only", "--output", str(output)], environment={})
            self.assertEqual(status, 0)
            self.assertFalse(output.exists())


if __name__ == "__main__":
    unittest.main()
