#!/usr/bin/env bash
# Runs Blinder's Python services natively (outside Docker), each in the background
# with its own log file in .run/. Used by `make dev` and, on Apple silicon, by `make up`
# for the PaddleOCR worker.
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
    api) echo "uv run $EXTRAS blinder api --migrate --reload" ;;
    ingest) echo "uv run $EXTRAS blinder ingest" ;;
    worker-objects) echo "uv run $EXTRAS blinder worker objects" ;;
    worker-embed) echo "uv run $EXTRAS blinder worker embed" ;;
    cleanup) echo "uv run $EXTRAS blinder cleanup --loop" ;;
    worker-ocr) echo "uv run $EXTRAS blinder worker ocr" ;;
    *) echo "unknown service: $1" >&2; return 1 ;;
  esac
}
ORDER=(api ingest worker-objects worker-embed worker-ocr cleanup)

load_env() {
  # Host-side addresses: containers publish their ports on localhost.
  set -a
  # shellcheck disable=SC1091
  [[ -f "$ROOT/.env" ]] && source "$ROOT/.env"
  set +a
  export S3_ACCESS_KEY="${S3_ACCESS_KEY:-${MINIO_ROOT_USER:-blinder}}"
  export S3_SECRET_KEY="${S3_SECRET_KEY:-${MINIO_ROOT_PASSWORD:-}}"
  export LIVEKIT_PUBLIC_URL="${LIVEKIT_PUBLIC_URL:-ws://${PUBLIC_HOST:-127.0.0.1}:7880}"
  export BLINDER_MODELS_DIR="${BLINDER_MODELS_DIR:-$ROOT/models/weights}"
  export HF_HOME="${HF_HOME:-$ROOT/models/weights/hf}"
  export YOLO_CONFIG_DIR="${YOLO_CONFIG_DIR:-$ROOT/models/weights/ultralytics}"
  # When the API runs in Docker but OCR runs natively, the native worker reaches the
  # containers through their published ports.
  export KAFKA_BOOTSTRAP="${KAFKA_BOOTSTRAP_HOST:-localhost:19092}"
}

is_running() { [[ -f "$RUN/$1.pid" ]] && kill -0 "$(cat "$RUN/$1.pid")" 2>/dev/null; }

start_one() {
  local name="$1" cmd
  cmd="$(cmd_for "$name")" || exit 1
  if is_running "$name"; then echo "$name already running (pid $(cat "$RUN/$name.pid"))"; return; fi
  load_env
  (cd "$ROOT/server" && nohup $cmd >"$RUN/$name.log" 2>&1 & echo $! >"$RUN/$name.pid")
  echo "started $name (pid $(cat "$RUN/$name.pid"), log .run/$name.log)"
}

stop_one() {
  local name="$1"
  if is_running "$name"; then
    local pid; pid="$(cat "$RUN/$name.pid")"
    pkill -TERM -P "$pid" 2>/dev/null || true
    kill -TERM "$pid" 2>/dev/null || true
    echo "stopped $name"
  fi
  rm -f "$RUN/$name.pid"
}

case "${1:-}" in
  start) for n in "${ORDER[@]}"; do start_one "$n"; done ;;
  stop) for n in "${ORDER[@]}"; do stop_one "$n"; done ;;
  status) for n in "${ORDER[@]}"; do is_running "$n" && echo "$n: running" || echo "$n: stopped"; done ;;
  start-one) start_one "$2" ;;
  stop-one) stop_one "$2" ;;
  *) echo "usage: $0 start|stop|status|start-one <name>|stop-one <name>"; exit 2 ;;
esac
