#!/bin/bash
set -euo pipefail

PANEL_ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
PANEL_SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
PANEL_PLATFORM=$(xcrun --sdk iphonesimulator --show-sdk-platform-path)
PANEL_WORK=$(mktemp -d "${TMPDIR:-/tmp}/mikshat-carplay-panels.XXXXXX")
trap 'rm -rf "$PANEL_WORK"' EXIT

# Only application localization/formatting bridges are stubbed. Production
# sources and the actual native tests use real CarPlay/UIKit/XCTest declarations.
cat > "$PANEL_WORK/Localization.swift" <<'SWIFT'
import Foundation
func L(_ key: String) -> String { key }
enum DistanceFormatter {
  static func distanceString(fromMeters meters: Double) -> String { String(meters) }
}
SWIFT

python3 - "$PANEL_ROOT/iphone/Maps/Tests/Classes/CarPlay/CarPlayTripPanelPresenterTests.swift" "$PANEL_WORK/PanelTests.swift" <<'PY'
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
marker = '@testable import Organic_Maps__Debug_\n'
if source.count(marker) != 1:
    raise SystemExit('Expected exactly one app-module import in the actual panel tests.')
Path(sys.argv[2]).write_text(source.replace(marker, ''))
PY

xcrun swiftc -typecheck -swift-version 5 \
  -sdk "$PANEL_SDK" -target arm64-apple-ios15.0-simulator \
  -F "$PANEL_PLATFORM/Developer/Library/Frameworks" \
  -module-name MikshatCarPlayPanelSDKCheck \
  "$PANEL_ROOT/iphone/Maps/Core/CarPlay/CarPlaySharedGuidanceState.swift" \
  "$PANEL_ROOT/iphone/Maps/Core/CarPlay/CarPlayTripMetrics.swift" \
  "$PANEL_ROOT/iphone/Maps/UI/CarPlay/CarPlayTripPanelPresenter.swift" \
  "$PANEL_WORK/Localization.swift" "$PANEL_WORK/PanelTests.swift"

printf 'Production CarPlay panel sources typechecked against %s with iOS 15 deployment checks.\n' "$PANEL_SDK"

python3 "$PANEL_ROOT/mikshat/tests/carplay/probe_panels.py" \
  --output-dir "$PANEL_ROOT/build/carplay-sdk-preflight"
