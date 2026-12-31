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
field_flags=(-parse-as-library)
if [[ "$(uname -s)" == Linux ]]; then
  field_flags+=(-I "$field_root/mikshat/tests/field-features/linux-modules")
  if [[ -n "${MIKSHAT_TEST_SQLITE_INCLUDE:-}" ]]; then field_flags+=(-Xcc "-I$MIKSHAT_TEST_SQLITE_INCLUDE"); fi
  if [[ -n "${MIKSHAT_TEST_SQLITE_LIB:-}" ]]; then field_flags+=(-L "$MIKSHAT_TEST_SQLITE_LIB"); fi
fi
swiftc "${field_flags[@]}" \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatFieldCalculations.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/Weather/MikshatWeatherData.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatSeasonalPolicy.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatFieldTransport.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatFieldDownload.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatSeasonalSource.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatSeasonalDelivery.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatSeasonalReader.swift" \
  "$field_root/mikshat/tests/field-features/PackageValidationTests.swift" \
  -o "$field_build/package-tests"
"$field_build/package-tests" "$field_build"
swiftc "${field_flags[@]}" \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatFieldCalculations.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/Weather/MikshatWeatherData.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatSeasonalPolicy.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatFieldTransport.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatFieldDownload.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatSeasonalSource.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatSeasonalDelivery.swift" \
  "$field_root/iphone/Maps/UI/Mikshat/MikshatSeasonalReader.swift" \
  "$field_root/mikshat/tests/field-features/SeasonalDeliveryTests.swift" \
  -o "$field_build/seasonal-tests"
"$field_build/seasonal-tests" "$field_root"
