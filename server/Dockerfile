# Blinder server image (API, ingest, workers, cleanup — one image, different commands).
# Build context: the REPOSITORY ROOT (it also needs shared/ and the door model export).
#   EXTRAS="--extra vision"               default (arm64 or amd64): OpenCV, YOLO, SigLIP 2
#   EXTRAS="--extra vision --extra ocr"   amd64 only: + PaddleOCR (Paddle has no Linux ARM wheel)
FROM python:3.13.16-slim-bookworm

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_HTTP_TIMEOUT=300

RUN apt-get update \
 && apt-get install -y --no-install-recommends curl libgl1 libglib2.0-0 libgomp1 \
 && rm -rf /var/lib/apt/lists/*
COPY --from=ghcr.io/astral-sh/uv:0.13.1 /uv /uvx /bin/

ARG EXTRAS="--extra vision"
WORKDIR /app/server

# 1. dependencies only (cached layer while the code changes)
COPY server/pyproject.toml server/uv.lock server/README.md ./
# (plain RUN, no BuildKit cache mounts: works with the legacy builder too; the cache is removed
#  in the same layer so it never bloats the image)
RUN uv sync --frozen --no-dev --no-install-project ${EXTRAS} && rm -rf /root/.cache/uv

# 2. the code + shared phrases/word lists + the fine-tuned door model
COPY server/ ./
COPY shared/ /app/shared/
COPY models/door-yolo/export/ /app/models/door-yolo/export/
RUN uv sync --frozen --no-dev ${EXTRAS} && rm -rf /root/.cache/uv

ENV PATH="/app/server/.venv/bin:${PATH}" \
    BLINDER_MODELS_DIR=/models \
    BLINDER_DATA_DIR=/data \
    HF_HOME=/models/hf \
    YOLO_CONFIG_DIR=/models/ultralytics \
    PADDLE_PDX_CACHE_HOME=/models/paddlex

# Run as an unprivileged user; /models and /data are volumes it owns.
RUN useradd --create-home --uid 10001 blinder \
 && mkdir -p /models /data \
 && chown blinder:blinder /models /data
USER blinder

# AWS images (BAKE_MODELS=1, built by CodeBuild) carry the model weights inside the image:
# containers start without downloading ~2 GB and never need Hugging Face at runtime.
# Locally the weights live in the `models` volume instead (make models).
ARG BAKE_MODELS=0
RUN if [ "$BAKE_MODELS" = "1" ]; then PADDLE_PDX_MODEL_SOURCE=huggingface blinder models; fi

EXPOSE 8000
CMD ["blinder", "api", "--migrate"]
