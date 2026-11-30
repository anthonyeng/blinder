#!/usr/bin/env bash
# Run a round-1 fine-tune script in models/door-yolo's env (ultralytics 8.4.183, torch, coremltools 9) plus
# the extras YOLOE needs (same as models/apple-detection/yoloe_blinder.py). No pyproject / lock is changed.
#   models/claude-teacher/finetune/py.sh evaluate.py selftest
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$1"; shift
cd "$HERE/../../apple-detection"
exec uv run --project ../door-yolo --no-sync --with scikit-learn --with pycocotools --with lvis \
  --with 'clip @ git+https://github.com/ultralytics/CLIP.git' python -W ignore "$HERE/$script" "$@"
