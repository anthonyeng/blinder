#!/usr/bin/env bash
# Stand in for the iPhone: publish a walk (one of the test-set walks) into the LiveKit room as a
# WebRTC video track, exactly like the app does. Useful without a phone, and as a demo fallback.
#
#   scripts/simulate-phone.sh [walk-id] [fps]      default: proxy-00-en, 10 fps
#
# Like a real phone it signs in to an account first: the server only records video from phones
# signed in to an account. It uses its own account, "phone-simulator@blinder.local" (created on
# first use; its password is derived from SESSION_SECRET, so nothing new is stored), and signs
# out again at the end. Ask about what it saw from the dashboard, with that account selected.
#
# Needs: ffmpeg, the LiveKit CLI (`lk`), python3, the stack running (make up / make dev), and the
# synthetic walks (make testset) or a recorded walk with frames/ in tests/testset/walks/.
set -euo pipefail
cd "$(dirname "$0")/.."
WALK="${1:-proxy-00-en}"
FPS="${2:-10}"
API="${BLINDER_API:-http://localhost:8000}"

DIR="tests/testset/walks/$WALK"
[[ -d "$DIR/frames" ]] || DIR="tests/testset/synthetic/build/walks/$WALK"
[[ -d "$DIR/frames" ]] || { echo "no frames for walk '$WALK' (run: make testset)"; exit 1; }
command -v ffmpeg >/dev/null || { echo "ffmpeg is required (brew install ffmpeg)"; exit 1; }
command -v lk >/dev/null || { echo "the LiveKit CLI is required (brew install livekit-cli)"; exit 1; }

set -a; source .env; set +a
EMAIL="phone-simulator@blinder.local"
PASSWORD="$(printf 'simulator:%s' "$SESSION_SECRET" | shasum -a 256 | cut -c1-32)"
json() { python3 -c "import json, sys; print(json.load(sys.stdin)$1)"; }

# 1. sign in (the first time: create the account), like the app's email sign-in
BODY="{\"email\":\"$EMAIL\",\"password\":\"$PASSWORD\",\"device_name\":\"Phone simulator\"}"
RESPONSE="$(curl -s -w '\n%{http_code}' -H 'content-type: application/json' -d "$BODY" "$API/api/account/signin")"
if [[ "$(tail -1 <<<"$RESPONSE")" != "200" ]]; then
  RESPONSE="$(curl -s -w '\n%{http_code}' -H 'content-type: application/json' -d "$BODY" "$API/api/account/signup")"
fi
[[ "$(tail -1 <<<"$RESPONSE")" =~ ^20[01]$ ]] || { echo "could not sign in: $(head -1 <<<"$RESPONSE")"; exit 1; }
TOKEN="$(head -1 <<<"$RESPONSE" | json "['token']")"
ACCOUNT="$(head -1 <<<"$RESPONSE" | json "['account']['id']")"
AUTH="Authorization: Bearer $TOKEN"
trap 'curl -s -o /dev/null -X POST -H "$AUTH" "$API/api/account/signout"' EXIT  # sign out at the end

# 2. our LiveKit identity, exactly as the server gives it to a phone (phone-<device id>)
IDENTITY="$(curl -s -X POST -H "$AUTH" "$API/api/livekit/token" | json "['identity']")"

# 3. one walk frame per second of walk time, shown at $FPS fps. WebRTC needs H.264 baseline, no B-frames.
OUT="$(mktemp -d)/walk.h264"
ffmpeg -loglevel error -y -framerate 1 -i "$DIR/frames/%06d.jpg" \
  -vf "fps=$FPS,scale=960:720,format=yuv420p" -c:v libx264 -profile:v baseline -level 3.1 -bf 0 \
  -g $((FPS * 2)) -an -f h264 "$OUT"
echo "publishing $WALK ($(ls "$DIR/frames" | wc -l | tr -d ' ') s) to room ${LIVEKIT_ROOM:-blinder}"
echo "  as $IDENTITY, account $EMAIL ($ACCOUNT) ..."
lk room join --url "ws://localhost:7880" --api-key "${LIVEKIT_API_KEY:-blinder}" \
  --api-secret "$LIVEKIT_API_SECRET" --identity "$IDENTITY" \
  --publish "$OUT" --fps "$FPS" --exit-after-publish "${LIVEKIT_ROOM:-blinder}"
echo "done: on the dashboard, pick the account $EMAIL to see its Timeline and ask about it"
