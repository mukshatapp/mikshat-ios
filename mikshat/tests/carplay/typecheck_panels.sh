#!/bin/bash
set -euo pipefail

PANEL_ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
PANEL_SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
PANEL_WORK=$(mktemp -d "${TMPDIR:-/tmp}/mikshat-carplay-panels.XXXXXX")
trap 'rm -rf "$PANEL_WORK"' EXIT

# Only application localization/formatting bridges are stubbed. Production
# sources use real CarPlay/UIKit declarations; the package below compiles and
# runs the actual XCTest methods with Xcode's complete test SDK configuration.
cat > "$PANEL_WORK/Localization.swift" <<'SWIFT'
import Foundation
func L(_ key: String) -> String { key }
enum DistanceFormatter {
  static func distanceString(fromMeters meters: Double) -> String { String(meters) }
}
SWIFT

xcrun swiftc -typecheck -swift-version 5 \
  -sdk "$PANEL_SDK" -target arm64-apple-ios15.0-simulator \
  -module-name MikshatCarPlayPanelSDKCheck \
  "$PANEL_ROOT/iphone/Maps/Core/CarPlay/CarPlaySharedGuidanceState.swift" \
  "$PANEL_ROOT/iphone/Maps/Core/CarPlay/CarPlayTripMetrics.swift" \
  "$PANEL_ROOT/iphone/Maps/UI/CarPlay/CarPlayTripPanelPresenter.swift" \
  "$PANEL_WORK/Localization.swift"

printf 'Production CarPlay panel sources typechecked against %s with iOS 15 deployment checks.\n' "$PANEL_SDK"

python3 "$PANEL_ROOT/mikshat/tests/carplay/probe_panels.py" \
  --output-dir "$PANEL_ROOT/build/carplay-sdk-preflight"
