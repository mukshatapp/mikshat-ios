#!/usr/bin/env bash
set -euo pipefail
field_root="$(cd "$(dirname "$0")/../../.." && pwd)"
field_build="$(mktemp -d "${TMPDIR:-/tmp}/mikshat-field-tests.XXXXXX")"
trap 'rm -rf "$field_build"' EXIT
swiftc -parse-as-library \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatFieldCalculations.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/Weather/MikshatWeatherData.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatSeasonalPolicy.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatFieldTransport.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatWaterSources.swift" \
  "$field_root/mikshat/tests/field-features/FieldCalculationsTests.swift" \
  -o "$field_build/field-tests"
"$field_build/field-tests" "$field_root"
