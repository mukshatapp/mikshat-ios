#!/usr/bin/env python3
"""Verify trusted GitHub Actions evidence for the exact checked-out commit.

Reads public GitHub evidence anonymously by default. GITHUB_READ_TOKEN is optional
for repositories or API quotas that require authentication. A local receipt is an
audit artifact, never an input that can bypass the authoritative checks.

The default mode requires all native and Linux checks. The explicit Codemagic
mode verifies only external Linux checks; its caller must run every Mac native
check in the current Codemagic build before distribution.
"""

import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request


REPOSITORY = "mukshatapp/mikshat-ios"
CARPLAY_WORKFLOW = ".github/workflows/mikshat-carplay.yml"
GPU_WORKFLOW = ".github/workflows/mikshat-outdoor-gpu.yml"
REQUIRED_CHECKS = {
    "Weather, entitlement and CarPlay SDK checks": CARPLAY_WORKFLOW,
    "Actual compact weather UIKit preflight": CARPLAY_WORKFLOW,
    "Native 2 km map detail and style regressions": CARPLAY_WORKFLOW,
    "CarPlay, weather and app regressions (ar)": CARPLAY_WORKFLOW,
    "CarPlay, weather and app regressions (en)": CARPLAY_WORKFLOW,
    "render": GPU_WORKFLOW,
    "Pre-upload iOS phone/tablet and vehicle regressions": CARPLAY_WORKFLOW,
}
LINUX_REQUIRED_CHECKS = {
    "Native 2 km map detail and style regressions": CARPLAY_WORKFLOW,
    "render": GPU_WORKFLOW,
}
COMPLETE_MODE = "complete"
CODEMAGIC_NATIVE_VALIDATION_MODE = "codemagic-native-validation"
ALLOWED_EVENTS = {"push", "workflow_dispatch"}
SHA_PATTERN = re.compile(r"[0-9a-fA-F]{40}\Z")
PAGE_SIZE = 100
MAX_PAGES = 10
REQUEST_TIMEOUT = 12
API_BUDGET_SECONDS = 100
MAX_RESPONSE_BYTES = 8 * 1024 * 1024


class VerificationError(Exception):
    """An expected, credential-safe verification failure."""


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, request, response, code, message, headers, new_url):
        raise VerificationError("GitHub API redirected; verify the configured repository before retrying.")


class GitHubAPI:
    def __init__(self, token=None, opener=None, clock=time.monotonic):
        self._token = token
        self._opener = opener or urllib.request.build_opener(NoRedirect())
        self._clock = clock
        self._deadline = clock() + API_BUDGET_SECONDS

    def get(self, path):
        remaining = self._deadline - self._clock()
        if remaining <= 0:
            raise VerificationError("GitHub verification exceeded its 100-second API budget; retry the upload.")
        headers = {
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "Mikshat-tested-commit-gate",
        }
        if self._token:
            headers["Authorization"] = "Bearer " + self._token
        request = urllib.request.Request("https://api.github.com" + path, headers=headers)
        try:
            with self._opener.open(request, timeout=min(REQUEST_TIMEOUT, remaining)) as response:
                payload = response.read(MAX_RESPONSE_BYTES + 1)
        except urllib.error.HTTPError as error:
            hint = ""
            if error.code in (401, 403, 429):
                hint = "; check read access/API quota, or supply GITHUB_READ_TOKEN"
            raise VerificationError(f"GitHub API returned HTTP {error.code}{hint}. No verification was accepted.") from None
        except (urllib.error.URLError, TimeoutError, OSError):
            raise VerificationError("GitHub API could not be reached within the request timeout; retry the upload.") from None
        if len(payload) > MAX_RESPONSE_BYTES:
            raise VerificationError("GitHub API response exceeded the bounded response size.")
        try:
            document = json.loads(payload)
        except (UnicodeDecodeError, json.JSONDecodeError):
            raise VerificationError("GitHub API returned invalid JSON; no verification was accepted.") from None
        if not isinstance(document, dict):
            raise VerificationError("GitHub API returned an unexpected response shape.")
        return document

    def pages(self, path, collection):
        items = []
        seen = set()
        total = 0
        separator = "&" if "?" in path else "?"
        for page in range(1, MAX_PAGES + 1):
            document = self.get(f"{path}{separator}per_page={PAGE_SIZE}&page={page}")
            batch = document.get(collection)
            count = document.get("total_count")
            if (not isinstance(batch, list) or len(batch) > PAGE_SIZE or
                    not isinstance(count, int) or isinstance(count, bool) or count < 0):
                raise VerificationError("GitHub API returned an invalid paginated response.")
            total = max(total, count)
            for item in batch:
                identifier = item.get("id") if isinstance(item, dict) else None
                if not valid_id(identifier) or identifier in seen:
                    raise VerificationError("GitHub API pagination contained invalid or repeated evidence.")
                seen.add(identifier)
            items.extend(batch)
            if len(batch) < PAGE_SIZE:
                if len(items) < total:
                    raise VerificationError("GitHub API pagination was incomplete; retry the upload.")
                return items
        raise VerificationError("GitHub evidence exceeded the pagination limit; no verification was accepted.")


def valid_id(value):
    return isinstance(value, int) and not isinstance(value, bool) and value > 0


def mapping(value):
    return value if isinstance(value, dict) else {}


def repository_name(value):
    name = mapping(value).get("full_name")
    return name.lower() if isinstance(name, str) else None


def normalize_commit(value, label):
    if not isinstance(value, str) or not SHA_PATTERN.fullmatch(value):
        raise VerificationError(f"{label} must be a full 40-character commit SHA.")
    return value.lower()


def checked_out_commit(repo_root, requested=None, environment=None):
    environment = os.environ if environment is None else environment
    try:
        head = subprocess.run(
            ["git", "rev-parse", "HEAD"], cwd=repo_root, check=True,
            capture_output=True, text=True, timeout=10,
        ).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        raise VerificationError("Cannot read the checked-out Git HEAD; distribution is blocked.") from None
    head = normalize_commit(head, "Checked-out HEAD")
    for label, value in (("--commit", requested), ("CM_COMMIT", environment.get("CM_COMMIT"))):
        if value is not None:
            if normalize_commit(value, label) != head:
                raise VerificationError(f"{label} does not match checked-out HEAD; build the exact verified commit.")
    return head


def require_success(value, description):
    if value.get("status") != "completed" or value.get("conclusion") != "success":
        status = value.get("status")
        conclusion = value.get("conclusion")
        known_status = status if isinstance(status, str) and status in {
            "queued", "in_progress", "waiting", "pending", "completed",
        } else "unknown"
        known_conclusion = conclusion if isinstance(conclusion, str) and conclusion in {
            "success", "failure", "neutral", "cancelled", "skipped", "timed_out", "action_required", "stale", None,
        } else "unknown"
        if conclusion is None:
            known_conclusion = None
        raise VerificationError(f"{description}: {known_status}/{known_conclusion}; completed/success is required.")


def required_checks(mode):
    if mode == COMPLETE_MODE:
        return REQUIRED_CHECKS
    if mode == CODEMAGIC_NATIVE_VALIDATION_MODE:
        return LINUX_REQUIRED_CHECKS
    raise VerificationError("Unknown verification mode; no verification was accepted.")


def validate_run(run, workflow, commit, repo, *, require_complete_success=True):
    if not valid_id(run.get("id")) or not valid_id(run.get("run_attempt")):
        raise VerificationError(f"{workflow}: invalid workflow run identity.")
    if run.get("head_sha") != commit:
        raise VerificationError(f"{workflow}: workflow evidence belongs to a different commit.")
    if repository_name(run.get("repository")) != repo:
        raise VerificationError(f"{workflow}: workflow evidence belongs to a different repository.")
    if repository_name(run.get("head_repository")) != repo:
        raise VerificationError(f"{workflow}: workflow source is not the configured repository.")
    if (run.get("path") != workflow or not isinstance(run.get("event"), str) or
            run["event"] not in ALLOWED_EVENTS):
        raise VerificationError(f"{workflow}: untrusted workflow path or source event.")
    if not valid_id(run.get("check_suite_id")):
        raise VerificationError(f"{workflow}: missing workflow check suite identity.")
    if require_complete_success:
        require_success(run, workflow)
    else:
        # Only the main workflow can still be awaiting/failing its Mac jobs.
        # The selected Linux check and its actual job remain mandatory successes.
        status, conclusion = run.get("status"), run.get("conclusion")
        if status == "completed":
            valid_state = isinstance(conclusion, str) and conclusion in {
                "success", "failure", "cancelled", "timed_out",
            }
        else:
            valid_state = isinstance(status, str) and status in {
                "queued", "in_progress", "waiting", "pending", "requested",
            } and conclusion is None
        if not valid_state:
            raise VerificationError(f"{workflow}: invalid workflow state for external Linux evidence.")


def check_identity(check, name, repo, commit):
    if check.get("head_sha") != commit:
        raise VerificationError(f"{name}: check evidence belongs to a different commit.")
    if mapping(check.get("app")).get("slug") != "github-actions":
        raise VerificationError(f"{name}: check was not produced by GitHub Actions.")
    require_success(check, name)
    details_url = check.get("details_url")
    match = re.fullmatch(
        r"https://github\.com/" + re.escape(repo) + r"/actions/runs/([1-9][0-9]*)/job/([1-9][0-9]*)/?",
        details_url, flags=re.IGNORECASE,
    ) if isinstance(details_url, str) else None
    if not match:
        raise VerificationError(f"{name}: check does not link to an Actions job in the configured repository.")
    return int(match.group(1)), int(match.group(2))


def verify(api, repo, commit, mode=COMPLETE_MODE):
    checks_required = required_checks(mode)
    if repo.lower() != REPOSITORY:
        raise VerificationError(f"Only {REPOSITORY} is an approved verification source.")
    repo = repo.lower()
    commit = normalize_commit(commit, "Commit")
    prefix = f"/repos/{repo}"
    checks = api.pages(f"{prefix}/commits/{commit}/check-runs?filter=all", "check_runs")
    latest_checks = {}
    for check in checks:
        name = check.get("name")
        if isinstance(name, str) and name in checks_required and check["id"] > latest_checks.get(name, {}).get("id", 0):
            latest_checks[name] = check

    issues = []
    identities = {}
    for name in checks_required:
        if name not in latest_checks:
            required_work = "the full validation workflow" if mode == COMPLETE_MODE else "the required Linux checks"
            issues.append(f"{name}: missing; run {required_work} for this commit.")
            continue
        try:
            identities[name] = check_identity(latest_checks[name], name, repo, commit)
        except VerificationError as error:
            issues.append(str(error))

    runs = {}
    for workflow in dict.fromkeys(checks_required.values()):
        filename = urllib.parse.quote(workflow.rsplit("/", 1)[-1], safe="")
        candidates = api.pages(
            f"{prefix}/actions/workflows/{filename}/runs?head_sha={commit}", "workflow_runs",
        )
        if not candidates:
            issues.append(f"{workflow}: no workflow run for this exact commit.")
            continue
        candidate = max(candidates, key=lambda run: run["id"])
        run = api.get(f"{prefix}/actions/runs/{candidate['id']}")
        try:
            if run.get("id") != candidate["id"]:
                raise VerificationError(f"{workflow}: workflow run identity changed unexpectedly.")
            require_complete_success = mode == COMPLETE_MODE or workflow != CARPLAY_WORKFLOW
            validate_run(run, workflow, commit, repo, require_complete_success=require_complete_success)
            runs[workflow] = run
        except VerificationError as error:
            issues.append(str(error))

    evidence = []
    for name, (run_id, job_id) in identities.items():
        workflow = checks_required[name]
        run = runs.get(workflow)
        if run is None:
            continue
        check = latest_checks[name]
        if run_id != run["id"] or mapping(check.get("check_suite")).get("id") != run["check_suite_id"]:
            run_description = "latest successful run" if mode == COMPLETE_MODE else "latest run"
            issues.append(f"{name}: check is not from the {run_description} of {workflow}.")
            continue
        job = api.get(f"{prefix}/actions/jobs/{job_id}")
        try:
            expected_check_url = f"https://api.github.com/repos/{repo}/check-runs/{check['id']}"
            if (job.get("id") != job_id or job.get("run_id") != run_id or job.get("head_sha") != commit or
                    job.get("name") != name or job.get("check_run_url") != expected_check_url or
                    not valid_id(job.get("run_attempt")) or job["run_attempt"] > run["run_attempt"]):
                raise VerificationError(f"{name}: Actions job identity does not match the selected check and commit.")
            require_success(job, name)
        except VerificationError as error:
            issues.append(str(error))
            continue
        evidence.append({
            "name": name, "check_id": check["id"], "workflow": workflow,
            "run_id": run_id, "run_attempt": run["run_attempt"],
            "job_id": job_id, "job_attempt": job["run_attempt"], "url": check["details_url"],
        })
    if issues:
        raise VerificationError("Required verification is incomplete:\n- " + "\n- ".join(issues))
    return evidence


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", default=REPOSITORY)
    parser.add_argument("--commit", help="Exact checked-out SHA (defaults to CM_COMMIT/current Git HEAD).")
    parser.add_argument("--mode", choices=(COMPLETE_MODE, CODEMAGIC_NATIVE_VALIDATION_MODE), default=COMPLETE_MODE,
                        help="Default: require all seven checks. Codemagic mode certifies only external Linux checks; "
                             "all Mac native checks must run in the current Codemagic build.")
    parser.add_argument("--output", type=Path, default=Path("build/tested-commit/receipt.json"))
    args = parser.parse_args(argv)
    receipt = {
        "schema": 1, "passed": False, "repository": REPOSITORY, "commit": None,
        "verified_at": datetime.now(timezone.utc).isoformat(),
        "mode": args.mode,
        "verificationScope": "github-complete" if args.mode == COMPLETE_MODE else "github-linux-only",
        "macNativeChecksCertified": False,
        "requiresCodemagicNativeValidation": args.mode == CODEMAGIC_NATIVE_VALIDATION_MODE,
        "required_checks": list(required_checks(args.mode)), "checks": [],
    }
    try:
        receipt["commit"] = checked_out_commit(Path(__file__).resolve().parents[2], args.commit)
        receipt["checks"] = verify(GitHubAPI(os.environ.get("GITHUB_READ_TOKEN")), args.repo, receipt["commit"], args.mode)
        receipt["passed"] = True
        receipt["macNativeChecksCertified"] = args.mode == COMPLETE_MODE
    except VerificationError as error:
        receipt["error"] = str(error)
    try:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(receipt, indent=2) + "\n", encoding="utf-8")
    except OSError:
        print("Cannot write the verification receipt; distribution is blocked.", file=sys.stderr)
        return 1
    if not receipt["passed"]:
        print(receipt["error"], file=sys.stderr)
        if args.mode == COMPLETE_MODE:
            print("Run/wait for the full required GitHub Actions validation at this exact commit, then retry Codemagic.",
                  file=sys.stderr)
        else:
            print("Run/wait for the required Linux GitHub Actions checks at this exact commit. "
                  "All Mac native checks remain mandatory in the current Codemagic build.", file=sys.stderr)
        return 1
    if args.mode == COMPLETE_MODE:
        print(f"All {len(REQUIRED_CHECKS)} required checks passed exact commit {receipt['commit']}.")
    else:
        print(f"Both required external Linux checks passed exact commit {receipt['commit']}.")
        print("This gate does not certify Mac native checks. They must all pass in the current Codemagic build.")
    print(f"Verification receipt: {args.output}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
