#!/usr/bin/env bash
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/../../.." && pwd)"
prayer_tmp="$(mktemp -d "${TMPDIR:-/tmp}/mikshat-prayer-tests.XXXXXX")"
trap 'rm -rf "$prayer_tmp"' EXIT
swiftc -parse-as-library -module-cache-path "$prayer_tmp/module-cache" \
  "$repo_root/iphone/Maps/UI/Mikshat/MikshatPrayerTimes.swift" \
  "$repo_root/iphone/Maps/UI/Mikshat/Weather/MikshatWeatherData.swift" \
  "$repo_root/iphone/Maps/UI/Mikshat/Weather/MikshatWeatherStripPolicy.swift" \
  "$repo_root/mikshat/tests/prayer-times/PrayerTimesTests.swift" \
  -o "$prayer_tmp/prayer-tests"
"$prayer_tmp/prayer-tests"
