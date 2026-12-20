import hashlib
import importlib.util
import json
from pathlib import Path
import re
import subprocess
import tempfile
import unittest


SPEC = importlib.util.spec_from_file_location("weather_ui_probe", Path(__file__).with_name("probe_ui.py"))
PROBE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PROBE)


class WeatherUIProbeTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.cases, self.manifest, self.host = PROBE.prepare_project(self.root, "en")

    def test_hosted_project_preserves_actual_tests_sources_viewports_and_catalogs(self):
        production = self.root / "Sources" / PROBE.MODULE
        tests = self.root / "Tests" / (PROBE.MODULE + "Tests")
        self.assertEqual(len(self.cases), 7)
        self.assertEqual(self.host["appBundleIdentifier"], PROBE.HOST_BUNDLE_ID)
        self.assertEqual(self.host["scheme"], PROBE.MODULE)
        project = Path(self.host["project"])
        self.assertTrue(project.is_dir())
        project_text = (project / "project.pbxproj").read_text()
        self.assertIn('"TEST_HOST" = "$(BUILT_PRODUCTS_DIR)/' + PROBE.MODULE + '.app/' + PROBE.MODULE + '";',
                      project_text)
        self.assertIn('"BUNDLE_LOADER" = "$(TEST_HOST)";', project_text)
        self.assertFalse((self.root / "Package.swift").exists())
        for source in (PROBE.CONTROLLER, PROBE.DATA, PROBE.FORECAST, PROBE.OFFLINE, PROBE.FONT):
            self.assertEqual((production / source.name).read_bytes(), source.read_bytes())
            record = self.manifest[str(source.relative_to(PROBE.ROOT))]
            self.assertEqual(record["sha256"], hashlib.sha256(source.read_bytes()).hexdigest())
            self.assertEqual(record["revision"], "working-tree")
        for font in PROBE.FONT_FILES:
            self.assertEqual((production / "Resources/fonts" / font.name).read_bytes(), font.read_bytes())
            self.assertIn(str(font.relative_to(PROBE.ROOT)), self.manifest)
        self.assertEqual((tests / PROBE.TEST_SOURCE.name).read_text(), PROBE.TEST_SOURCE.read_text().replace(
            "@testable import Organic_Maps__Debug_\n", f"@testable import {PROBE.MODULE}\n"))
        viewport = PROBE.extract_enum(PROBE.VIEWPORT_SOURCE.read_text(), "ResponsiveFixtureViewport")
        self.assertTrue(viewport.startswith("@MainActor\nenum ResponsiveFixtureViewport"))
        self.assertEqual((tests / "ResponsiveFixtureViewport.swift").read_text(),
                         "import UIKit\nimport XCTest\n\n" + viewport)
        for language in ("en", "ar"):
            catalog = PROBE.ROOT / f"iphone/Maps/LocalizedStrings/{language}.lproj/Localizable.strings"
            self.assertEqual((production / "Resources" / (language + ".lproj") / catalog.name).read_bytes(),
                             catalog.read_bytes())

    def baseline_log(self, extra_error="", omit_case=None):
        lines = []
        for case in self.cases:
            if case == omit_case:
                continue
            identity = f"-[Probe.{PROBE.TEST_CLASS} {case}]"
            lines.append(f"Test Case '{identity}' started.")
            if case == PROBE.BASELINE_CASE:
                lines.append(f"WeatherTests.swift:57: error: {identity} : "
                             f"XCTAssertLessThanOrEqual failed: (42) is greater than (21) - {PROBE.BASELINE_MESSAGE}")
                lines.append(f"Test Case '{identity}' failed (1 second).")
            else:
                lines.append(f"Test Case '{identity}' passed (1 second).")
        lines.append(extra_error)
        path = self.root / "baseline.log"
        path.write_text("\n".join(lines))
        return path

    def test_diagnostic_accepts_only_the_exact_known_failure(self):
        result = subprocess.CompletedProcess([], 65)
        self.assertTrue(PROBE.baseline_failure_is_exact(self.baseline_log(), self.cases, result))
        interrupted = self.baseline_log()
        text = interrupted.read_text().replace("' started.",
            "'2026-11-29 15:00:00.123+0000 Probe[123:abc] MIKSHAT_WEATHER_UI_PROBE_LANGUAGE en en\n started.", 1)
        interrupted.write_text(text)
        self.assertTrue(PROBE.baseline_failure_is_exact(interrupted, self.cases, result))
        self.assertFalse(PROBE.baseline_failure_is_exact(
            self.baseline_log("WeatherTests.swift:80: error: -[Probe.MikshatWeatherViewTests testOther] : "
                              "XCTAssertTrue failed - unexpected problem"), self.cases, result))
        self.assertFalse(PROBE.baseline_failure_is_exact(
            self.baseline_log(omit_case=self.cases[-1]), self.cases, result))
        self.assertFalse(PROBE.baseline_failure_is_exact(
            self.baseline_log(), self.cases, subprocess.CompletedProcess([], 0)))

    def test_process_context_requires_one_real_reported_documents_directory(self):
        documents = self.root / "Documents"
        documents.mkdir()
        context = {"documents": str(documents), "bundleIdentifier": PROBE.HOST_BUNDLE_ID}
        line = "2026-11-29 15:00:00.123+0000 Probe[123:abc] " + PROBE.CONTEXT_MARKER + " " + json.dumps(context)
        path = self.root / "context.log"
        path.write_text(line + "\nTest Case 'other output' passed.\n")
        self.assertEqual(PROBE.native_context(path), context)
        for invalid in ("", line + "\n" + line, line.replace(str(documents), "relative/Documents"),
                        line.replace(str(documents), str(documents / "missing")),
                        line.replace(PROBE.HOST_BUNDLE_ID, "com.apple.dt.xctest.tool")):
            with self.subTest(log=invalid):
                path.write_text(invalid)
                with self.assertRaises(ValueError):
                    PROBE.native_context(path)

    def test_command_cleanup_and_upload_budgets_fit_the_actual_workflow(self):
        workflow = (PROBE.ROOT / ".github/workflows/mikshat-carplay.yml").read_text()
        section = workflow.split("  weather-ui:\n", 1)[1].split("  native:\n", 1)[0]
        limits = [int(value) for value in re.findall(r"timeout-minutes:\s*(\d+)", section)]
        self.assertEqual(len(limits), 3)
        job_minutes, execute_minutes, result_upload_minutes = limits
        # Allow bounded group termination in addition to the cleanup budget.
        self.assertLess(PROBE.PREFLIGHT_BUDGET_SECONDS + 2 * PROBE.CLEANUP_COMMAND_SECONDS + 7,
                        execute_minutes * 60)
        self.assertLessEqual(execute_minutes + 3 + result_upload_minutes, job_minutes)
        self.assertLessEqual(PROBE.STARTUP_BUDGET_SECONDS + PROBE.XCODEBUILD_BUDGET_SECONDS,
                             PROBE.PREFLIGHT_BUDGET_SECONDS)
        lightweight = section.index("name: Preserve weather UIKit logs, summaries and images first")
        results = section.index("name: Preserve failed weather UIKit result bundle separately")
        self.assertLess(lightweight, results)
        self.assertIn("!build/weather-ui-preflight/**/*.xcresult/**", section[lightweight:results])
        for extension in ("log", "json", "jsonl", "txt", "png"):
            self.assertIn("build/weather-ui-preflight/**/*." + extension, section[lightweight:results])
        self.assertEqual(len(self.cases), 7)


if __name__ == "__main__":
    unittest.main()
