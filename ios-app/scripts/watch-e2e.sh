#!/usr/bin/env bash
# Apple Watch end-to-end test on a paired iPhone + Apple Watch simulator:
#   watch UI → WatchConnectivity → Blinder on the phone → stand-in server → phone → watch UI.
#
#   scripts/watch-e2e.sh
#
# 1. builds Blinder (with the watch app inside) and the watch UI tests,
# 2. starts the stand-in server (../tests/watch_standin/server.py, Python stdlib) on 127.0.0.1,
# 3. installs both apps and grants microphone / speech / camera access,
# 4. signs the phone in through its email form (BlinderUITests/WatchE2ESignInTests),
# 5. runs BlinderWatchUITests/WatchLinkE2ETests on the watch: status, ask by text (Siri path),
#    ask with the button (recording), door alert, signed out.
#
# Simulators: BLINDER_E2E_PHONE / BLINDER_E2E_WATCH (UDIDs of a paired pair), BLINDER_E2E_PORT.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="/opt/homebrew/bin:$PATH"

PHONE="${BLINDER_E2E_PHONE:-5835703D-E89A-4AC2-A850-54D9A4DB9676}"
WATCH="${BLINDER_E2E_WATCH:-44AA75B2-AA4C-4826-AE52-24D4E86E884A}"
PORT="${BLINDER_E2E_PORT:-8765}"
DERIVED=build/DerivedData
RESULTS=build/WatchE2E
SERVER_URL="http://127.0.0.1:$PORT"

if [[ ! -d Blinder.xcodeproj || project.yml -nt Blinder.xcodeproj ]]; then
  xcodegen generate --quiet
fi

xcrun simctl bootstatus "$PHONE" -b >/dev/null
xcrun simctl bootstatus "$WATCH" -b >/dev/null

beautify() { if command -v xcbeautify >/dev/null; then xcbeautify; else cat; fi; }

echo "== Building (phone + watch)"
xcodebuild -project Blinder.xcodeproj -scheme Blinder -destination "platform=iOS Simulator,id=$PHONE" \
  -derivedDataPath "$DERIVED" -skipPackagePluginValidation -quiet build-for-testing
xcodebuild -project Blinder.xcodeproj -scheme BlinderWatch -destination "platform=watchOS Simulator,id=$WATCH" \
  -derivedDataPath "$DERIVED" -skipPackagePluginValidation -quiet build-for-testing

PHONE_APP="$DERIVED/Build/Products/Debug-iphonesimulator/Blinder.app"
WATCH_APP="$DERIVED/Build/Products/Debug-watchsimulator/BlinderWatch.app"
BUNDLE="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$PHONE_APP/Info.plist")"
WATCH_BUNDLE="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$WATCH_APP/Info.plist")"

echo "== Stand-in server on $SERVER_URL"
mkdir -p "$RESULTS"
python3 ../tests/watch_standin/server.py --port "$PORT" --phone "$PHONE" --bundle "$BUNDLE" \
  >"$RESULTS/server.log" 2>&1 &
SERVER_PID=$!
cleanup() {
  kill "$SERVER_PID" 2>/dev/null || true
  xcrun simctl terminate "$PHONE" "$BUNDLE" 2>/dev/null || true
  xcrun simctl terminate "$WATCH" "$WATCH_BUNDLE" 2>/dev/null || true
}
trap cleanup EXIT
for _ in $(seq 1 50); do
  curl -sf "$SERVER_URL/health" >/dev/null && break
  sleep 0.2
done
curl -sf "$SERVER_URL/health" >/dev/null || { echo "stand-in server did not start"; cat "$RESULTS/server.log"; exit 1; }

echo "== Installing and granting permissions"
xcrun simctl install "$PHONE" "$PHONE_APP"
xcrun simctl install "$WATCH" "$WATCH_APP"
for service in microphone speech-recognition camera; do
  xcrun simctl privacy "$PHONE" grant "$service" "$BUNDLE" || true
done
xcrun simctl privacy "$WATCH" grant microphone "$WATCH_BUNDLE" || true

status=0
rm -rf "$RESULTS/phone.xcresult" "$RESULTS/watch.xcresult"

echo "== Phone: sign in against the stand-in server"
TEST_RUNNER_STANDIN_URL="$SERVER_URL" xcodebuild -project Blinder.xcodeproj -scheme Blinder \
  -destination "platform=iOS Simulator,id=$PHONE" -derivedDataPath "$DERIVED" -skipPackagePluginValidation \
  -resultBundlePath "$RESULTS/phone.xcresult" \
  -only-testing:BlinderUITests/WatchE2ESignInTests test-without-building | beautify || status=$?
if [[ $status -ne 0 ]]; then
  echo "Phone sign-in failed; the watch tests need a signed-in phone."
  exit "$status"
fi

echo "== Watch: end-to-end tests"
TEST_RUNNER_STANDIN_URL="$SERVER_URL" xcodebuild -project Blinder.xcodeproj -scheme BlinderWatch \
  -destination "platform=watchOS Simulator,id=$WATCH" -derivedDataPath "$DERIVED" -skipPackagePluginValidation \
  -resultBundlePath "$RESULTS/watch.xcresult" \
  test-without-building | beautify || status=$?

echo "== What the stand-in server saw"
curl -s "$SERVER_URL/_test/log"; echo
echo "Results: $RESULTS/watch.xcresult, server log: $RESULTS/server.log"
exit "$status"
