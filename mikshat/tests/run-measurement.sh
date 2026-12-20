#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
measurement_tmp="$(mktemp -d "${TMPDIR:-/tmp}/mikshat-measurement-tests.XXXXXX")"
trap 'rm -rf "$measurement_tmp"' EXIT
"${SWIFTC:-swiftc}" -parse-as-library -swift-version 5 \
  -module-cache-path "$measurement_tmp/module-cache" \
  "$repo_root/iphone/Maps/UI/Mikshat/MikshatMeasurement.swift" \
  "$repo_root/mikshat/tests/MeasurementTests.swift" \
  -o "$measurement_tmp/measurement-tests"
"$measurement_tmp/measurement-tests"
