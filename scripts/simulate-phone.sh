#!/usr/bin/env bash
# Stand in for the iPhone: publish a walk (one of the test-set walks) into LiveKit as a WebRTC
# video track named "camera", with `detections` packets (YOLO11 boxes, ~5 a second), exactly like
# the app does. Useful without a phone, and as a demo fallback.
#
#   scripts/simulate-phone.sh [walk-id] [fps]      default: proxy-00-en, 10 fps
#   LOOP=1 scripts/simulate-phone.sh               play the walk again and again until Ctrl-C
#
# Like a real phone it signs in to an account first, and publishes into the room the server
# names in its token: that account's own room, person-<account id> (docs/STREAMING.md). By
# default it uses its own account, "phone-simulator@blinder.local" (created on first use; its
# password is derived from SESSION_SECRET, so nothing new is stored). PHONE_EMAIL and
# PHONE_PASSWORD sign in to an existing person's account instead (e.g. a person a family member
# looks after, to see the walk on their /home). It signs out again at the end.
#
# Needs: python3, the server's uv environment (ultralytics for the boxes; without it, video
# only), the stack running (make up / make dev), and the synthetic walks (make testset) or a
# recorded walk with frames/ in tests/testset/walks/.
set -euo pipefail
cd "$(dirname "$0")/.."
WALK="${1:-proxy-00-en}"
FPS="${2:-10}"
API="${BLINDER_API:-http://localhost:8000}"

DIR="tests/testset/walks/$WALK"
[[ -d "$DIR/frames" ]] || DIR="tests/testset/synthetic/build/walks/$WALK"
[[ -d "$DIR/frames" ]] || { echo "no frames for walk '$WALK' (run: make testset)"; exit 1; }
command -v uv >/dev/null || { echo "uv is required (https://docs.astral.sh/uv/)"; exit 1; }

set -a; source .env; set +a
EMAIL="${PHONE_EMAIL:-phone-simulator@blinder.local}"
PASSWORD="${PHONE_PASSWORD:-$(printf 'simulator:%s' "$SESSION_SECRET" | shasum -a 256 | cut -c1-32)}"
json() { python3 -c "import json, sys; print(json.load(sys.stdin)$1)"; }

# 1. sign in (the first time: create the account), like the app's email sign-in
BODY="{\"email\":\"$EMAIL\",\"password\":\"$PASSWORD\",\"device_name\":\"Phone simulator\"}"
RESPONSE="$(curl -s -w '\n%{http_code}' -H 'content-type: application/json' -d "$BODY" "$API/api/account/signin")"
if [[ "$(tail -1 <<<"$RESPONSE")" != "200" && -z "${PHONE_EMAIL:-}" ]]; then
  RESPONSE="$(curl -s -w '\n%{http_code}' -H 'content-type: application/json' -d "$BODY" "$API/api/account/signup")"
fi
[[ "$(tail -1 <<<"$RESPONSE")" =~ ^20[01]$ ]] || { echo "could not sign in: $(head -1 <<<"$RESPONSE")"; exit 1; }
TOKEN="$(head -1 <<<"$RESPONSE" | json "['token']")"
ACCOUNT="$(head -1 <<<"$RESPONSE" | json "['account']['id']")"
AUTH="Authorization: Bearer $TOKEN"
trap 'curl -s -o /dev/null -X POST -H "$AUTH" "$API/api/account/signout"' EXIT  # sign out at the end

# 2. a phone's LiveKit token, exactly as the server gives it to the app: identity phone-<device
#    id>, publish only, the account's own room
GRANT="$(curl -s -X POST -H "$AUTH" "$API/api/livekit/token")"
IDENTITY="$(json "['identity']" <<<"$GRANT")"
ROOM="$(json "['room']" <<<"$GRANT")"
LK_TOKEN="$(json "['token']" <<<"$GRANT")"
echo "publishing $WALK ($(ls "$DIR/frames" | wc -l | tr -d ' ') s) to room $ROOM"
echo "  as $IDENTITY, account $EMAIL ($ACCOUNT) ..."

# 3. one walk frame per second of walk time, shown at $FPS fps, with the boxes the phone would send
(cd server && uv run python ../scripts/simulate_phone.py --url "${LIVEKIT_URL_LOCAL:-ws://localhost:7880}" \
  --token "$LK_TOKEN" --frames "../$DIR/frames" --fps "$FPS" ${LOOP:+--loop})
echo "done: on the dashboard, pick the account $EMAIL to see its Timeline and ask about it"
