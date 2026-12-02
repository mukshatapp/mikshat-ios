import contextlib
import copy
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import urllib.error


ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location("verify_tested_commit", ROOT / "mikshat/ci/verify_tested_commit.py")
gate = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(gate)
COMMIT = "a" * 40
OTHER_COMMIT = "b" * 40
PREFIX = "/repos/" + gate.REPOSITORY


class EvidenceAPI:
    def __init__(self):
        self.checks = []
        self.runs = {}
        self.jobs = {}
        self.workflow_runs = {}
        for index, (name, workflow) in enumerate(gate.REQUIRED_CHECKS.items(), 1):
            run_id = 100 if workflow == gate.CARPLAY_WORKFLOW else 200
            suite_id = run_id + 1
            job_id = 1000 + index
            self.runs[run_id] = {
                "id": run_id, "run_attempt": 1, "head_sha": COMMIT, "path": workflow,
                "event": "push", "status": "completed", "conclusion": "success", "check_suite_id": suite_id,
                "repository": {"full_name": gate.REPOSITORY}, "head_repository": {"full_name": gate.REPOSITORY},
            }
            self.workflow_runs[workflow] = [self.runs[run_id]]
            self.checks.append({
                "id": index, "name": name, "head_sha": COMMIT, "app": {"slug": "github-actions"},
                "status": "completed", "conclusion": "success", "check_suite": {"id": suite_id},
                "details_url": f"https://github.com/{gate.REPOSITORY}/actions/runs/{run_id}/job/{job_id}",
            })
            self.jobs[job_id] = {
                "id": job_id, "name": name, "head_sha": COMMIT, "run_id": run_id, "run_attempt": 1,
                "status": "completed", "conclusion": "success",
                "check_run_url": f"https://api.github.com/repos/{gate.REPOSITORY}/check-runs/{index}",
            }

    def pages(self, path, collection):
        if collection == "check_runs":
            return copy.deepcopy(self.checks)
        for workflow, runs in self.workflow_runs.items():
            if f"/workflows/{workflow.rsplit('/', 1)[-1]}/runs?" in path:
                return copy.deepcopy(runs)
        raise AssertionError(path)

    def get(self, path):
        identifier = int(path.rsplit("/", 1)[-1])
        if "/actions/jobs/" in path:
            return copy.deepcopy(self.jobs[identifier])
        return copy.deepcopy(self.runs[identifier])


class GateTests(unittest.TestCase):
    def setUp(self):
        self.api = EvidenceAPI()

    def verify(self):
        return gate.verify(self.api, gate.REPOSITORY, COMMIT)

    def test_complete_exact_commit_accepts_all_required_checks(self):
        evidence = self.verify()
        self.assertEqual({item["name"] for item in evidence}, set(gate.REQUIRED_CHECKS))
        self.assertEqual(len(evidence), 7)

    def test_required_coverage_includes_phone_tablet_vehicle_and_render(self):
        self.assertIn("Pre-upload iOS phone/tablet and vehicle regressions", gate.REQUIRED_CHECKS)
        self.assertEqual(gate.REQUIRED_CHECKS["render"], gate.GPU_WORKFLOW)

    def test_missing_and_empty_checks_list_actionable_names(self):
        for checks in ([], self.api.checks[:-1]):
            with self.subTest(checks=len(checks)):
                self.api.checks = checks
                with self.assertRaisesRegex(gate.VerificationError, "Pre-upload iOS phone/tablet and vehicle regressions: missing"):
                    self.verify()

    def test_wrong_commit_is_never_accepted(self):
        self.api.checks[0]["head_sha"] = OTHER_COMMIT
        with self.assertRaisesRegex(gate.VerificationError, "different commit"):
            self.verify()

    def test_every_non_success_check_state_is_rejected(self):
        for status, conclusion in (
            ("queued", None), ("in_progress", None), ("completed", "skipped"), ("completed", "neutral"),
            ("completed", "cancelled"), ("completed", "failure"), ("completed", "timed_out"),
        ):
            with self.subTest(status=status, conclusion=conclusion):
                self.api.checks[0].update(status=status, conclusion=conclusion)
                with self.assertRaisesRegex(gate.VerificationError, "completed/success is required"):
                    self.verify()

    def test_older_success_cannot_mask_newer_failure_or_pending_check(self):
        for status, conclusion in (("completed", "failure"), ("queued", None)):
            with self.subTest(status=status):
                newer = dict(self.api.checks[0], id=999, status=status, conclusion=conclusion)
                self.api.checks.append(newer)
                with self.assertRaisesRegex(gate.VerificationError, "Weather, entitlement and CarPlay SDK checks"):
                    self.verify()
                self.api.checks.pop()

    def test_newest_check_selected_independent_of_page_order(self):
        old = dict(self.api.checks[0], id=0, conclusion="failure")
        self.api.checks.insert(0, old)
        self.assertEqual(len(self.verify()), 7)

    def test_wrong_check_app_is_rejected(self):
        self.api.checks[0]["app"]["slug"] = "untrusted"
        with self.assertRaisesRegex(gate.VerificationError, "not produced by GitHub Actions"):
            self.verify()

    def test_newer_wrong_source_cannot_mask_itself_with_an_older_trusted_pass(self):
        self.api.checks.append(dict(self.api.checks[0], id=999, app={"slug": "other"}))
        with self.assertRaisesRegex(gate.VerificationError, "not produced by GitHub Actions"):
            self.verify()

    def test_job_details_require_canonical_repository_url(self):
        for url in (
            "https://github.com/attacker/mikshat-ios/actions/runs/100/job/1001",
            f"https://github.com.evil.test/{gate.REPOSITORY}/actions/runs/100/job/1001",
            f"https://github.com/{gate.REPOSITORY}/actions/runs/100/job/1001?repo=other",
        ):
            with self.subTest(url=url):
                self.api.checks[0]["details_url"] = url
                with self.assertRaisesRegex(gate.VerificationError, "configured repository"):
                    self.verify()

    def test_untrusted_workflow_run_fields_fail_closed(self):
        changes = (
            {"head_sha": OTHER_COMMIT}, {"path": ".github/workflows/other.yml"}, {"event": "pull_request"},
            {"repository": {"full_name": "attacker/other"}}, {"head_repository": {"full_name": "attacker/other"}},
            {"status": "in_progress", "conclusion": None}, {"conclusion": "failure"},
            {"check_suite_id": None}, {"run_attempt": None},
        )
        for change in changes:
            with self.subTest(change=change):
                self.api = EvidenceAPI()
                self.api.runs[100].update(change)
                with self.assertRaises(gate.VerificationError):
                    self.verify()

    def test_newer_workflow_without_checks_blocks_older_pass(self):
        newer = dict(self.api.runs[100], id=300, status="queued", conclusion=None)
        self.api.runs[300] = newer
        self.api.workflow_runs[gate.CARPLAY_WORKFLOW].append(newer)
        with self.assertRaisesRegex(gate.VerificationError, "queued/None"):
            self.verify()

    def test_old_checks_do_not_match_a_newer_successful_run(self):
        newer = dict(self.api.runs[100], id=300)
        self.api.runs[300] = newer
        self.api.workflow_runs[gate.CARPLAY_WORKFLOW].append(newer)
        with self.assertRaisesRegex(gate.VerificationError, "not from the latest successful run"):
            self.verify()

    def test_newer_pending_workflow_attempt_blocks_old_success(self):
        self.api.runs[100].update(run_attempt=2, status="in_progress", conclusion=None)
        with self.assertRaisesRegex(gate.VerificationError, "in_progress/None"):
            self.verify()

    def test_successful_partial_rerun_preserves_other_successful_jobs(self):
        self.api.runs[100]["run_attempt"] = 2
        self.api.jobs[1001]["run_attempt"] = 2
        self.assertEqual(len(self.verify()), 7)

    def test_job_identity_cannot_point_at_unrelated_evidence(self):
        changes = (
            {"id": 999}, {"head_sha": OTHER_COMMIT}, {"run_id": 999}, {"run_attempt": 2},
            {"name": "fake"}, {"check_run_url": "https://api.github.com/repos/attacker/x/check-runs/1"},
            {"conclusion": "skipped"},
        )
        for change in changes:
            with self.subTest(change=change):
                self.api = EvidenceAPI()
                self.api.jobs[1001].update(change)
                with self.assertRaises(gate.VerificationError):
                    self.verify()

    def test_wrong_check_suite_is_rejected(self):
        self.api.checks[0]["check_suite"]["id"] = 999
        with self.assertRaisesRegex(gate.VerificationError, "not from the latest successful run"):
            self.verify()

    def test_malformed_nested_evidence_is_an_actionable_rejection(self):
        for target, key, value in (
            ("check", "app", None), ("check", "details_url", None), ("check", "check_suite", None),
            ("check", "status", []), ("check", "conclusion", []),
            ("run", "repository", None), ("run", "head_repository", {"full_name": 1}),
            ("run", "event", []),
        ):
            with self.subTest(target=target, key=key):
                self.api = EvidenceAPI()
                evidence = self.api.checks[0] if target == "check" else self.api.runs[100]
                evidence[key] = value
                with self.assertRaises(gate.VerificationError):
                    self.verify()

    def test_missing_workflow_run_is_rejected(self):
        self.api.workflow_runs[gate.GPU_WORKFLOW] = []
        with self.assertRaisesRegex(gate.VerificationError, "no workflow run for this exact commit"):
            self.verify()

    def test_repository_override_cannot_trust_a_different_project(self):
        with self.assertRaisesRegex(gate.VerificationError, "approved verification source"):
            gate.verify(self.api, "attacker/other", COMMIT)

    def test_requested_and_codemagic_commit_must_equal_real_head(self):
        result = subprocess.CompletedProcess([], 0, stdout=COMMIT + "\n")
        with patch.object(gate.subprocess, "run", return_value=result):
            self.assertEqual(gate.checked_out_commit(ROOT, None, {}), COMMIT)
            self.assertEqual(gate.checked_out_commit(ROOT, COMMIT, {"CM_COMMIT": COMMIT}), COMMIT)
            for requested, environment in ((OTHER_COMMIT, {}), (COMMIT, {"CM_COMMIT": OTHER_COMMIT}), ("aaa", {})):
                with self.subTest(requested=requested, environment=environment):
                    with self.assertRaises(gate.VerificationError):
                        gate.checked_out_commit(ROOT, requested, environment)

    def test_cli_always_writes_failure_receipt_without_secret(self):
        secret = "do-not-leak-this-token"
        with tempfile.TemporaryDirectory() as folder:
            output = Path(folder) / "receipt.json"
            error = io.StringIO()
            with patch.object(gate, "checked_out_commit", return_value=COMMIT), \
                    patch.object(gate, "GitHubAPI", return_value=self.api), \
                    patch.object(gate.os, "environ", {"GITHUB_READ_TOKEN": secret}), contextlib.redirect_stderr(error):
                self.api.checks = []
                self.assertEqual(gate.main(["--output", str(output)]), 1)
            receipt = json.loads(output.read_text())
            self.assertFalse(receipt["passed"])
            self.assertEqual(receipt["commit"], COMMIT)
            self.assertNotIn(secret, output.read_text() + error.getvalue())


class CodemagicLinuxEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.api = EvidenceAPI()

    def verify(self):
        return gate.verify(self.api, gate.REPOSITORY, COMMIT, gate.CODEMAGIC_NATIVE_VALIDATION_MODE)

    def check(self, name):
        return next(check for check in self.api.checks if check["name"] == name)

    def test_fallback_certifies_exactly_the_two_external_linux_jobs(self):
        evidence = self.verify()
        self.assertEqual({item["name"] for item in evidence}, set(gate.LINUX_REQUIRED_CHECKS))
        self.assertEqual(len(evidence), 2)

    def test_absent_mac_checks_and_waiting_main_workflow_do_not_block_linux_evidence(self):
        self.api.checks = [check for check in self.api.checks if check["name"] in gate.LINUX_REQUIRED_CHECKS]
        for status, conclusion in (
            ("queued", None), ("in_progress", None), ("waiting", None),
            ("completed", "failure"), ("completed", "cancelled"), ("completed", "timed_out"),
        ):
            with self.subTest(status=status, conclusion=conclusion):
                self.api.runs[100].update(status=status, conclusion=conclusion)
                self.assertEqual(len(self.verify()), 2)
                with self.assertRaises(gate.VerificationError):
                    gate.verify(self.api, gate.REPOSITORY, COMMIT)

    def test_failed_mac_check_does_not_certify_it_as_a_pass(self):
        self.api.checks[0]["conclusion"] = "failure"
        self.api.runs[100]["conclusion"] = "failure"
        evidence = self.verify()
        self.assertNotIn(self.api.checks[0]["name"], {item["name"] for item in evidence})
        with self.assertRaises(gate.VerificationError):
            gate.verify(self.api, gate.REPOSITORY, COMMIT)

    def test_each_linux_check_still_requires_completed_success(self):
        for name in gate.LINUX_REQUIRED_CHECKS:
            for status, conclusion in (
                ("queued", None), ("in_progress", None), ("completed", "skipped"),
                ("completed", "cancelled"), ("completed", "failure"), ("completed", "timed_out"),
            ):
                with self.subTest(name=name, status=status, conclusion=conclusion):
                    self.api = EvidenceAPI()
                    self.check(name).update(status=status, conclusion=conclusion)
                    with self.assertRaisesRegex(gate.VerificationError, "completed/success is required"):
                        self.verify()

    def test_missing_linux_check_is_rejected(self):
        for name in gate.LINUX_REQUIRED_CHECKS:
            with self.subTest(name=name):
                self.api = EvidenceAPI()
                self.api.checks.remove(self.check(name))
                with self.assertRaisesRegex(gate.VerificationError, "missing"):
                    self.verify()

    def test_newer_linux_failure_or_pending_check_blocks_older_success(self):
        for name in gate.LINUX_REQUIRED_CHECKS:
            for status, conclusion in (("queued", None), ("completed", "failure")):
                with self.subTest(name=name, status=status):
                    self.api = EvidenceAPI()
                    self.api.checks.append(dict(self.check(name), id=999, status=status, conclusion=conclusion))
                    with self.assertRaises(gate.VerificationError):
                        self.verify()

    def test_linux_checks_keep_trusted_app_commit_suite_and_job_identity_guards(self):
        for target, change in (
            ("check", {"head_sha": OTHER_COMMIT}), ("check", {"app": {"slug": "untrusted"}}),
            ("check", {"check_suite": {"id": 999}}),
            ("job", {"run_id": 999}), ("job", {"head_sha": OTHER_COMMIT}),
            ("job", {"run_attempt": 2}), ("job", {"conclusion": "failure"}),
            ("run", {"path": ".github/workflows/untrusted.yml"}), ("run", {"event": "pull_request"}),
            ("run", {"head_sha": OTHER_COMMIT}), ("run", {"repository": {"full_name": "attacker/repo"}}),
        ):
            with self.subTest(target=target, change=change):
                self.api = EvidenceAPI()
                check = self.check("Native 2 km map detail and style regressions")
                job = self.api.jobs[int(check["details_url"].rsplit("/", 1)[-1])]
                {"check": check, "job": job, "run": self.api.runs[100]}[target].update(change)
                with self.assertRaises(gate.VerificationError):
                    self.verify()

    def test_latest_workflow_run_must_own_the_linux_evidence(self):
        newer = dict(self.api.runs[100], id=300, status="queued", conclusion=None)
        self.api.runs[300] = newer
        self.api.workflow_runs[gate.CARPLAY_WORKFLOW].append(newer)
        with self.assertRaisesRegex(gate.VerificationError, "not from the latest run"):
            self.verify()

    def test_partial_rerun_may_reuse_successful_same_commit_linux_job(self):
        self.api.runs[100].update(run_attempt=2, status="queued", conclusion=None)
        evidence = self.verify()
        item = next(item for item in evidence if item["workflow"] == gate.CARPLAY_WORKFLOW)
        self.assertEqual(item["run_attempt"], 2)
        self.assertEqual(item["job_attempt"], 1)

    def test_gpu_workflow_still_requires_overall_success(self):
        for status, conclusion in (("in_progress", None), ("completed", "failure")):
            with self.subTest(status=status, conclusion=conclusion):
                self.api.runs[200].update(status=status, conclusion=conclusion)
                with self.assertRaisesRegex(gate.VerificationError, "completed/success is required"):
                    self.verify()

    def test_pending_main_workflow_must_have_a_valid_lifecycle(self):
        for status, conclusion in (
            (None, None), ([], None), ("unknown", None), ("queued", "failure"),
            ("completed", None), ("completed", []), ("completed", "skipped"),
        ):
            with self.subTest(status=status, conclusion=conclusion):
                self.api.runs[100].update(status=status, conclusion=conclusion)
                with self.assertRaisesRegex(gate.VerificationError, "invalid workflow state"):
                    self.verify()

    def test_unknown_mode_cannot_supply_an_arbitrary_checks_subset(self):
        with self.assertRaisesRegex(gate.VerificationError, "Unknown verification mode"):
            gate.verify(self.api, gate.REPOSITORY, COMMIT, mode="skip-native")

    def test_cli_receipt_and_output_do_not_certify_native_checks(self):
        self.api.runs[100].update(status="in_progress", conclusion=None)
        with tempfile.TemporaryDirectory() as folder:
            output = Path(folder) / "receipt.json"
            printed = io.StringIO()
            with patch.object(gate, "checked_out_commit", return_value=COMMIT), \
                    patch.object(gate, "GitHubAPI", return_value=self.api), contextlib.redirect_stdout(printed):
                self.assertEqual(gate.main(["--mode", gate.CODEMAGIC_NATIVE_VALIDATION_MODE,
                                            "--output", str(output)]), 0)
            receipt = json.loads(output.read_text())
            self.assertTrue(receipt["passed"])
            self.assertEqual(receipt["verificationScope"], "github-linux-only")
            self.assertFalse(receipt["macNativeChecksCertified"])
            self.assertTrue(receipt["requiresCodemagicNativeValidation"])
            self.assertEqual(set(receipt["required_checks"]), set(gate.LINUX_REQUIRED_CHECKS))
            self.assertNotIn("All 7", printed.getvalue())
            self.assertIn("does not certify Mac native checks", printed.getvalue())

    def test_default_cli_still_certifies_all_seven_only_on_success(self):
        for success in (True, False):
            with self.subTest(success=success), tempfile.TemporaryDirectory() as folder:
                output = Path(folder) / "receipt.json"
                self.api = EvidenceAPI()
                if not success:
                    self.api.checks[0]["conclusion"] = "failure"
                with patch.object(gate, "checked_out_commit", return_value=COMMIT), \
                        patch.object(gate, "GitHubAPI", return_value=self.api), \
                        contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                    self.assertEqual(gate.main(["--output", str(output)]), 0 if success else 1)
                receipt = json.loads(output.read_text())
                self.assertEqual(receipt["mode"], gate.COMPLETE_MODE)
                self.assertEqual(receipt["verificationScope"], "github-complete")
                self.assertEqual(receipt["macNativeChecksCertified"], success)
                self.assertFalse(receipt["requiresCodemagicNativeValidation"])
                self.assertEqual(len(receipt["required_checks"]), 7)


class Response:
    def __init__(self, payload):
        self.payload = payload if isinstance(payload, bytes) else json.dumps(payload).encode()

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False

    def read(self, size):
        return self.payload[:size]


class Opener:
    def __init__(self, responses):
        self.responses = iter(responses)
        self.requests = []

    def open(self, request, timeout):
        self.requests.append((request, timeout))
        result = next(self.responses)
        if isinstance(result, Exception):
            raise result
        return Response(result)


class APIClientTests(unittest.TestCase):
    def test_pagination_reads_all_pages_with_filter_all(self):
        first = [{"id": i} for i in range(1, 101)]
        opener = Opener([{"check_runs": first, "total_count": 101}, {"check_runs": [{"id": 101}], "total_count": 101}])
        api = gate.GitHubAPI(opener=opener)
        checks = api.pages("/checks?filter=all", "check_runs")
        self.assertEqual(len(checks), 101)
        self.assertIn("filter=all&per_page=100&page=2", opener.requests[1][0].full_url)

    def test_pagination_rejects_incomplete_duplicate_or_invalid_pages(self):
        first = [{"id": i} for i in range(1, 101)]
        for responses in (
            [{"check_runs": [], "total_count": 1}],
            [{"check_runs": first, "total_count": 101}, {"check_runs": [{"id": 100}], "total_count": 101}],
            [{"check_runs": [{"id": "1"}], "total_count": 1}],
            [{"check_runs": None, "total_count": 0}],
        ):
            with self.subTest(responses=len(responses)):
                with self.assertRaises(gate.VerificationError):
                    gate.GitHubAPI(opener=Opener(responses)).pages("/checks", "check_runs")

    def test_pagination_has_finite_limit(self):
        pages = [{"check_runs": [{"id": page * 100 + i} for i in range(1, 101)], "total_count": 10000}
                 for page in range(gate.MAX_PAGES)]
        with self.assertRaisesRegex(gate.VerificationError, "pagination limit"):
            gate.GitHubAPI(opener=Opener(pages)).pages("/checks", "check_runs")

    def test_api_error_never_echoes_token_or_remote_body(self):
        secret = "private-token-example"
        for exception in (
            urllib.error.HTTPError("https://api.github.com/" + secret, 403, secret, {}, None),
            urllib.error.URLError(secret), TimeoutError(secret), OSError(secret),
        ):
            with self.subTest(exception=type(exception)):
                with self.assertRaises(gate.VerificationError) as caught:
                    gate.GitHubAPI(secret, opener=Opener([exception])).get("/test")
                self.assertNotIn(secret, str(caught.exception))

    def test_authentication_optional_and_timeout_is_bounded(self):
        for token in (None, "token"):
            opener = Opener([{}])
            gate.GitHubAPI(token, opener=opener).get("/test")
            request, timeout = opener.requests[0]
            self.assertLessEqual(timeout, gate.REQUEST_TIMEOUT)
            self.assertEqual(request.get_header("Authorization"), "Bearer token" if token else None)

    def test_global_api_deadline_fails_before_a_request(self):
        times = iter((0, gate.API_BUDGET_SECONDS + 1))
        opener = Opener([])
        api = gate.GitHubAPI(opener=opener, clock=lambda: next(times))
        with self.assertRaisesRegex(gate.VerificationError, "API budget"):
            api.get("/test")
        self.assertEqual(opener.requests, [])

    def test_malformed_and_oversized_api_responses_are_rejected(self):
        for response in (b"not-json", [], b"x" * (gate.MAX_RESPONSE_BYTES + 1)):
            with self.subTest(response=type(response)):
                with self.assertRaises(gate.VerificationError):
                    gate.GitHubAPI(opener=Opener([response])).get("/test")

    def test_redirects_are_rejected_before_forwarding_credentials(self):
        with self.assertRaisesRegex(gate.VerificationError, "redirected"):
            gate.NoRedirect().redirect_request(None, None, 301, "token", {}, "https://attacker.test")


if __name__ == "__main__":
    unittest.main()
