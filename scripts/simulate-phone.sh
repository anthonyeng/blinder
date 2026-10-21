#!/usr/bin/env bash
# Stand in for the iPhone: publish a walk (one of the test-set walks) into the LiveKit room as a
# WebRTC video track, exactly like the app does. Useful without a phone, and as a demo fallback.
#
#   scripts/simulate-phone.sh [walk-id] [fps]      default: proxy-00-en, 10 fps
#
# Needs: ffmpeg, the LiveKit CLI (`lk`), the stack running (make up / make dev), and the
# synthetic walks (make testset) or a recorded walk with frames/ in tests/testset/walks/.
set -euo pipefail
cd "$(dirname "$0")/.."
WALK="${1:-proxy-00-en}"
FPS="${2:-10}"

DIR="tests/testset/walks/$WALK"
[[ -d "$DIR/frames" ]] || DIR="tests/testset/synthetic/build/walks/$WALK"
[[ -d "$DIR/frames" ]] || { echo "no frames for walk '$WALK' (run: make testset)"; exit 1; }
command -v ffmpeg >/dev/null || { echo "ffmpeg is required (brew install ffmpeg)"; exit 1; }
command -v lk >/dev/null || { echo "the LiveKit CLI is required (brew install livekit-cli)"; exit 1; }

set -a; source .env; set +a
OUT="$(mktemp -d)/walk.h264"
# One walk frame per second of walk time, shown at $FPS fps. WebRTC needs H.264 baseline, no B-frames.
ffmpeg -loglevel error -y -framerate 1 -i "$DIR/frames/%06d.jpg" \
  -vf "fps=$FPS,scale=960:720,format=yuv420p" -c:v libx264 -profile:v baseline -level 3.1 -bf 0 \
  -g $((FPS * 2)) -an -f h264 "$OUT"
echo "publishing $WALK ($(ls "$DIR/frames" | wc -l | tr -d ' ') s) to room ${LIVEKIT_ROOM:-blinder} as phone-sim ..."
lk room join --url "ws://localhost:7880" --api-key "${LIVEKIT_API_KEY:-blinder}" \
  --api-secret "$LIVEKIT_API_SECRET" --identity phone-sim \
  --publish "$OUT" --fps "$FPS" --exit-after-publish "${LIVEKIT_ROOM:-blinder}"
echo "done: open the dashboard Timeline to see the kept frames"
