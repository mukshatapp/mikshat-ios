#!/bin/bash
set -euo pipefail

PANEL_ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
PANEL_SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
PANEL_WORK=$(mktemp -d "${TMPDIR:-/tmp}/mikshat-carplay-panels.XXXXXX")
trap 'rm -rf "$PANEL_WORK"' EXIT

# Only application localization is stubbed. The same production action factory
# used by the map/search templates is checked against real CarPlay declarations.
cat > "$PANEL_WORK/Localization.swift" <<'SWIFT'
import Foundation
func L(_ key: String) -> String { key }
SWIFT

xcrun swiftc -typecheck -swift-version 5 \
  -sdk "$PANEL_SDK" -target arm64-apple-ios15.0-simulator \
  -module-name MikshatCarPlayActionSDKCheck \
  "$PANEL_ROOT/iphone/Maps/Core/CarPlay/CarPlayActionTemplates.swift" \
  "$PANEL_WORK/Localization.swift"

printf 'Production CarPlay action templates typechecked against %s with iOS 15 deployment checks.\n' "$PANEL_SDK"

python3 "$PANEL_ROOT/mikshat/tests/carplay/probe_panels.py" \
  --output-dir "$PANEL_ROOT/build/carplay-sdk-preflight"
