#!/usr/bin/env bash
# Run a claude-teacher script in the door-yolo environment (ultralytics + torch) plus the few
# extra packages this tool needs. pyproject.toml / uv.lock of door-yolo are not changed.
#   ./models/claude-teacher/run.sh label.py --dry-run
#   ./models/claude-teacher/run.sh -m pytest models/claude-teacher/tests
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
cd "$REPO"
# openai-clip provides the `clip` tokenizer YOLOE's text encoder imports; it still needs pkg_resources.
WITH=(--with "anthropic>=2.14" --with pillow-heif --with openai-clip --with "setuptools<81")
if [[ "${1:-}" == "-m" ]]; then
  exec uv run --project models/door-yolo "${WITH[@]}" python -W ignore::UserWarning "$@"
fi
script="$1"; shift
exec uv run --project models/door-yolo "${WITH[@]}" python -W ignore::UserWarning "$HERE/$script" "$@"
