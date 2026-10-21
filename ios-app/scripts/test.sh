#!/usr/bin/env bash
# Runs the XCTest unit tests and UI tests on an iOS simulator.
#   scripts/test.sh                      # everything
#   scripts/test.sh -only-testing:BlinderTests   # unit tests only
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ! -d Blinder.xcodeproj || project.yml -nt Blinder.xcodeproj ]]; then
  xcodegen generate --quiet
fi

UDID="$(./scripts/pick-simulator.sh)"
echo "Testing on simulator $UDID"
rm -rf build/TestResults.xcresult

xcodebuild \
  -project Blinder.xcodeproj \
  -scheme Blinder \
  -destination "platform=iOS Simulator,id=$UDID" \
  -derivedDataPath build/DerivedData \
  -resultBundlePath build/TestResults.xcresult \
  -skipPackagePluginValidation \
  test "$@" | { command -v xcbeautify >/dev/null && xcbeautify || cat; }
exit "${PIPESTATUS[0]}"
