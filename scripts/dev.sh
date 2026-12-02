#!/usr/bin/env bash
# Runs Blinder's Python services natively (outside Docker), each in the background
# with its own log file in .run/. Used by `make dev` and, on Apple silicon, by `make up`
# for the PaddleOCR worker.
#
# LiveKit too, when it is installed (brew install livekit): Docker on the Mac (Colima) cannot
# forward UDP, so a real iPhone's WebRTC video falls back to TCP through the port forwarder and
# drops after ~25 s ("short ice connection"). Native LiveKit answers UDP on the Wi-Fi directly.
#
# MediaMTX too, when it is installed (brew install mediamtx): the second video output, LL-HLS for
# replay and as a fallback player (docs/STREAMING.md). "hls" is the bridge that feeds it from
# LiveKit; both listen on 127.0.0.1 only.
#
#   scripts/dev.sh start | stop | status
#   scripts/dev.sh start-one <name> | stop-one <name>
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
RUN="$ROOT/.run"
mkdir -p "$RUN"

# One virtualenv with everything (vision + PaddleOCR) on the Mac; Linux ARM has no Paddle wheel.
if [[ "$(uname -s)" == "Darwin" || "$(uname -m)" == "x86_64" ]]; then
  EXTRAS="--extra vision --extra ocr"
else
  EXTRAS="--extra vision"
fi

# name -> command (run from server/). A function, not an associative array: macOS ships bash 3.2.
cmd_for() {
  case "$1" in
    livekit) echo "livekit-server --config $ROOT/infra/livekit/livekit.yaml --node-ip ${PUBLIC_HOST:-127.0.0.1} --bind 0.0.0.0" ;;
    mediamtx) echo "mediamtx $ROOT/infra/mediamtx/mediamtx.yml" ;;
    hls) echo "uv run $EXTRAS python -m blinder.ingest.hls_bridge" ;;
    api) echo "uv run $EXTRAS blinder api --migrate --reload" ;;
    ingest) echo "uv run $EXTRAS blinder ingest" ;;
    verify) echo "uv run $EXTRAS blinder verify" ;;
    worker-objects) echo "uv run $EXTRAS blinder worker objects" ;;
    worker-embed) echo "uv run $EXTRAS blinder worker embed" ;;
    cleanup) echo "uv run $EXTRAS blinder cleanup --loop" ;;
    worker-ocr) echo "uv run $EXTRAS blinder worker ocr" ;;
    *) echo "unknown service: $1" >&2; return 1 ;;
  esac
}
ORDER=(api ingest verify worker-objects worker-embed worker-ocr cleanup)
if command -v livekit-server >/dev/null 2>&1; then
  ORDER=(livekit "${ORDER[@]}")  # the Makefile then leaves the LiveKit container stopped
  if command -v mediamtx >/dev/null 2>&1 && command -v ffmpeg >/dev/null 2>&1; then
    ORDER+=(mediamtx hls)
  fi
fi

load_env() {
  # Host-side addresses: containers publish their ports on localhost.
  set -a
  # shellcheck disable=SC1091
  [[ -f "$ROOT/.env" ]] && source "$ROOT/.env"
  set +a
  export S3_ACCESS_KEY="${S3_ACCESS_KEY:-${MINIO_ROOT_USER:-blinder}}"
  export S3_SECRET_KEY="${S3_SECRET_KEY:-${MINIO_ROOT_PASSWORD:-}}"
  # Follow the Mac across Wi-Fi networks: the router hands it a new address now and then
  # (2026-11-30: .20.175 -> .10.36 -> .10.53 in one evening). PUBLIC_HOST (LiveKit's ICE address)
  # is the Mac's CURRENT address: `auto`, or a value that is no longer an address of this Mac,
  # becomes the current one at every start (scripts/public-host.sh prints what it decided, and the
  # API logs `api.public_host`). Phones reach the Mac by its Bonjour name, so a new address needs a
  # restart, not a new server address on the phone. PUBLIC_HOST_AUTO=0 keeps .env's value as is.
  if [[ "${PUBLIC_HOST_AUTO:-1}" == "1" ]]; then
    PUBLIC_HOST="$("$ROOT/scripts/public-host.sh" "${PUBLIC_HOST:-auto}")"
    export PUBLIC_HOST
  fi
  # By address, not by Bonjour name: with the iPhone on a USB cable, <name>.local also resolves
  # to the cable's link-local address, and the phone kept using that route after the cable
  # link dropped (2026-11-30 23:15, docs/STREAMING.md round 3).
  export LIVEKIT_PUBLIC_URL="${LIVEKIT_PUBLIC_URL:-ws://${PUBLIC_HOST:-127.0.0.1}:7880}"
  export LIVEKIT_KEYS="${LIVEKIT_API_KEY:-blinder}: ${LIVEKIT_API_SECRET:-}"  # native LiveKit's API keys
  export BLINDER_MODELS_DIR="${BLINDER_MODELS_DIR:-$ROOT/models/weights}"
  export HF_HOME="${HF_HOME:-$ROOT/models/weights/hf}"
  export YOLO_CONFIG_DIR="${YOLO_CONFIG_DIR:-$ROOT/models/weights/ultralytics}"
  # When the API runs in Docker but OCR runs natively, the native worker reaches the
  # containers through their published ports.
  export KAFKA_BOOTSTRAP="${KAFKA_BOOTSTRAP_HOST:-localhost:19092}"
}

is_running() { [[ -f "$RUN/$1.pid" ]] && kill -0 "$(cat "$RUN/$1.pid")" 2>/dev/null; }

# The phone reaches LiveKit and the API at PUBLIC_HOST. If the Mac has moved to another Wi-Fi
# network (new address), every video connection fails silently: say so loudly
# (docs/STREAMING.md, "Mac changed networks").
check_public_host() {
  [[ -z "${PUBLIC_HOST:-}" || "$PUBLIC_HOST" == "127.0.0.1" ]] && return
  if ! ifconfig 2>/dev/null | grep -q "inet ${PUBLIC_HOST} "; then
    echo "WARNING: PUBLIC_HOST=${PUBLIC_HOST} is not an address of this Mac any more" \
      "(now: $(ipconfig getifaddr en0 2>/dev/null || echo unknown))." >&2
    echo "         Put the Mac back on the phone's Wi-Fi, or run 'make env' and restart, and set" \
      "the new address in the phone's server settings." >&2
  fi
}

start_one() {
  local name="$1" cmd
  load_env  # first: the commands use PUBLIC_HOST
  [[ "$name" == "livekit" || "$name" == "api" ]] && check_public_host
  cmd="$(cmd_for "$name")" || exit 1
  if is_running "$name"; then echo "$name already running (pid $(cat "$RUN/$name.pid"))"; return; fi
  # Keep the last run's log: a restart used to overwrite exactly the lines that explain it.
  [[ -f "$RUN/$name.log" ]] && mv -f "$RUN/$name.log" "$RUN/$name.prev.log"
  # shellcheck disable=SC2086  # $cmd is a command line: it must be split into words
  (cd "$ROOT/server" && nohup $cmd >"$RUN/$name.log" 2>&1 & echo $! >"$RUN/$name.pid")
  echo "started $name (pid $(cat "$RUN/$name.pid"), log .run/$name.log)"
}

stop_one() {
  local name="$1"
  if is_running "$name"; then
    local pid; pid="$(cat "$RUN/$name.pid")"
    pkill -TERM -P "$pid" 2>/dev/null || true
    kill -TERM "$pid" 2>/dev/null || true
    if [[ "$name" == "livekit" ]]; then
      # LiveKit only drains on the first SIGTERM and keeps its ports until every room is empty,
      # so an immediate start-one failed with "address already in use" and the phone could not
      # rejoin the draining server. A second signal makes it exit at once (clients reconnect).
      sleep 1
      kill -0 "$pid" 2>/dev/null && kill -TERM "$pid" 2>/dev/null
      for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
    fi
    # Wait until it (and its uv child) really exited, so an immediate start-one can bind its port
    # (12-01: a quick api restart failed with "Address already in use" and left the API down).
    for _ in $(seq 1 30); do
      kill -0 "$pid" 2>/dev/null || pgrep -P "$pid" >/dev/null 2>&1 || break
      sleep 0.5
    done
    kill -0 "$pid" 2>/dev/null && { pkill -KILL -P "$pid" 2>/dev/null; kill -KILL "$pid" 2>/dev/null; }
    echo "stopped $name"
  fi
  rm -f "$RUN/$name.pid"
}

case "${1:-}" in
  start) for n in "${ORDER[@]}"; do start_one "$n"; done ;;
  stop) for n in "${ORDER[@]}"; do stop_one "$n"; done ;;
  status) load_env; check_public_host; for n in "${ORDER[@]}"; do is_running "$n" && echo "$n: running" || echo "$n: stopped"; done ;;
  start-one) start_one "$2" ;;
  stop-one) stop_one "$2" ;;
  *) echo "usage: $0 start|stop|status|start-one <name>|stop-one <name>"; exit 2 ;;
esac
