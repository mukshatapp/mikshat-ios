"""Choose one increasing app/widget build number from Apple and Codemagic.

Only the integer candidate is written to stdout. Apple queries are read-only;
their captured output is never copied into errors because it may contain
account or authentication diagnostics.
"""

import argparse
import re
import subprocess
import sys


MINIMUM_BUILD_NUMBER = 4
QUERY_TIMEOUT_SECONDS = 120
INTEGER = re.compile(r"[0-9]+")
VERSION = re.compile(r"[0-9]+(?:\.[0-9]+){0,2}")
ANSI_ESCAPE = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
QUERIES = (
    ("get-latest-testflight-build-number", "--pre-release-version", "TestFlight"),
    ("get-latest-app-store-build-number", "--app-store-version", "App Store"),
)


class BuildNumberError(ValueError):
    pass


def integer(value, source, *, positive=False):
    if not isinstance(value, str) or INTEGER.fullmatch(value.strip()) is None:
        raise BuildNumberError(f"{source} must be an integer")
    result = int(value.strip())
    if positive and result < 1:
        raise BuildNumberError(f"{source} must be positive")
    return result


def select_next_build_number(project_build_number, apple_build_numbers):
    if type(project_build_number) is not int or project_build_number < 1:
        raise BuildNumberError("Codemagic project build number must be a positive integer")
    if not apple_build_numbers or any(type(value) is not int or value < 0 for value in apple_build_numbers):
        raise BuildNumberError("Completed Apple queries must provide nonnegative integer build numbers")
    return max(MINIMUM_BUILD_NUMBER, project_build_number, *(value + 1 for value in apple_build_numbers))


def query_latest_build(app_id, version, command, version_flag, source):
    try:
        result = subprocess.run(
            ["app-store-connect", command, app_id, version_flag, version, "--platform", "IOS"],
            capture_output=True, text=True, check=False, timeout=QUERY_TIMEOUT_SECONDS,
        )
    except (OSError, subprocess.SubprocessError):
        raise BuildNumberError(f"{source} build-number query could not complete") from None
    if result.returncode != 0:
        raise BuildNumberError(f"{source} build-number query failed; no build number was selected")
    if not isinstance(result.stdout, str):
        raise BuildNumberError(f"{source} build-number query did not return text")
    value = result.stdout.strip()
    if not value:
        # Codemagic's get-latest-* actions return None without printing an
        # integer when a train has no builds. Accept only their explicit,
        # successful absence message; empty/missing/error output is not zero.
        # https://github.com/codemagic-ci-cd/cli-tools/blob/master/src/codemagic/tools/app_store_connect/actions/latest_build_number_actions.py
        diagnostic = ANSI_ESCAPE.sub("", result.stderr) if isinstance(result.stderr, str) else ""
        absence = r"\bDid not find latest build for app " + re.escape(app_id) + r"\b"
        if re.search(absence, diagnostic):
            return 0
        raise BuildNumberError(f"{source} build-number query returned no confirmed result")
    return integer(value, f"{source} build-number result")


def next_build_number(app_id, version, previous_version, project_build_number):
    integer(app_id, "App Store application ID", positive=True)
    if not isinstance(version, str) or VERSION.fullmatch(version) is None:
        raise BuildNumberError("Target marketing version is invalid")
    if not isinstance(previous_version, str) or VERSION.fullmatch(previous_version) is None:
        raise BuildNumberError("Previous marketing version is invalid")
    if version == previous_version:
        raise BuildNumberError("Target and previous marketing versions must differ")
    project = integer(project_build_number, "Codemagic project build number", positive=True)
    builds = [query_latest_build(app_id, train, command, flag, source)
              for train in (version, previous_version) for command, flag, source in QUERIES]
    return select_next_build_number(project, builds)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app-id", required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--previous-version", required=True)
    parser.add_argument("--project-build-number", required=True)
    args = parser.parse_args(argv)
    try:
        value = next_build_number(args.app_id, args.version, args.previous_version, args.project_build_number)
    except BuildNumberError as error:
        print(f"Build-number selection failed: {error}", file=sys.stderr)
        return 1
    print(value)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
