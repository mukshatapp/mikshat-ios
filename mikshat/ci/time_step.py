#!/usr/bin/env python3
"""Record a CI command's elapsed time without changing its exit status."""

import argparse
import datetime
import json
import os
from pathlib import Path
import subprocess
import time


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--name", required=True)
    parser.add_argument("--output", type=Path, default=Path("build/ci-timings/steps.jsonl"))
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args(argv)
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not command:
        parser.error("a command is required after --")
    started = datetime.datetime.now(datetime.timezone.utc).isoformat()
    start = time.monotonic()
    code = 1
    try:
        code = subprocess.run(command, check=False).returncode
    except OSError as error:
        print(f"Unable to start {args.name}: {error}", flush=True)
        code = 127
    finally:
        elapsed = round(time.monotonic() - start, 3)
        # Do not store arguments or environment variables: they can contain credentials.
        result = {"name": args.name, "startedAt": started, "seconds": elapsed,
                  "exitCode": code, "commit": os.environ.get("CM_COMMIT", os.environ.get("GITHUB_SHA", ""))}
        args.output.parent.mkdir(parents=True, exist_ok=True)
        with args.output.open("a", encoding="utf-8") as stream:
            stream.write(json.dumps(result, sort_keys=True) + "\n")
        print(f"CI timing: {args.name}: {elapsed:.3f}s (exit {code})", flush=True)
    return code if code >= 0 else 128 - code


if __name__ == "__main__":
    raise SystemExit(main())
