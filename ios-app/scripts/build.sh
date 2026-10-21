#!/usr/bin/env bash
# Generates the Xcode project (if needed) and builds the app for an iOS simulator.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ! -d Blinder.xcodeproj || project.yml -nt Blinder.xcodeproj ]]; then
  xcodegen generate --quiet
fi

# `scripts/build.sh --device` compiles for a real iPhone without signing. It is the only way
# to type-check the Metal 4 code path: the simulator SDK does not contain the Metal 4 API.
if [[ "${1:-}" == "--device" ]]; then
  shift
  DESTINATION="generic/platform=iOS"
  set -- CODE_SIGNING_ALLOWED=NO "$@"
  echo "Building for a generic iOS device (unsigned)"
else
  UDID="$(./scripts/pick-simulator.sh)"
  DESTINATION="platform=iOS Simulator,id=$UDID"
  echo "Building for simulator $UDID"
fi

xcodebuild \
  -project Blinder.xcodeproj \
  -scheme Blinder \
  -destination "$DESTINATION" \
  -derivedDataPath build/DerivedData \
  -skipPackagePluginValidation \
  build "$@" | { command -v xcbeautify >/dev/null && xcbeautify || cat; }
exit "${PIPESTATUS[0]}"
