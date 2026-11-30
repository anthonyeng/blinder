"""Paths, model names and the API key (read from ~/blinder/.env at runtime, never printed)."""

from __future__ import annotations

import os
from pathlib import Path

PKG_DIR = Path(__file__).resolve().parent
TEACHER_DIR = PKG_DIR.parent  # models/claude-teacher
REPO_ROOT = TEACHER_DIR.parents[1]  # ~/blinder
ENV_FILE = REPO_ROOT / ".env"
YOLOE_WEIGHTS = REPO_ROOT / "models" / "weights" / "yolo" / "yoloe-11m-seg.pt"
YOLOE_URL = "https://github.com/ultralytics/assets/releases/download/v8.3.0/yoloe-11m-seg.pt"
DEFAULT_OUT = TEACHER_DIR / "data" / "dataset"
DRY_RUN_IMAGES = REPO_ROOT / "models" / "door-yolo" / "data" / "images" / "val"

MODELS = ("claude-opus-5-5", "claude-haiku-5-5")
DEFAULT_MODEL = "claude-opus-5-5"


def read_api_key(env_file: Path = ENV_FILE) -> str:
    """ANTHROPIC_API_KEY from the repo's .env ('' if missing or empty). The value is never logged."""
    if env_file.is_file():
        for line in env_file.read_text().splitlines():
            line = line.strip()
            if line.startswith("export "):
                line = line[len("export ") :].strip()
            if not line.startswith("ANTHROPIC_API_KEY="):
                continue
            value = line.split("=", 1)[1].strip()
            if " #" in value:
                value = value.split(" #", 1)[0].strip()
            if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
                value = value[1:-1]
            return value
    return os.environ.get("ANTHROPIC_API_KEY", "").strip()
