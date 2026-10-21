"""Prometheus metrics. Grafana's "Blinder" dashboard is built on these names."""

from __future__ import annotations

from prometheus_client import Counter, Gauge, Histogram, start_http_server

# Seconds buckets tuned for a voice assistant: most steps are 10 ms .. 3 s
_STEP_BUCKETS = (0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 0.75, 1.0, 1.5, 2.0, 2.5, 3.0, 5.0, 8.0, 13.0)

ASK_STEP_SECONDS = Histogram(
    "blinder_ask_step_seconds",
    "Time spent in each step of answering a question",
    ["step"],
    buckets=_STEP_BUCKETS,
)
ASK_TOTAL = Counter("blinder_ask_total", "Questions answered", ["language", "outcome"])
ASK_CONFIDENCE = Histogram(
    "blinder_ask_confidence",
    "Retrieval confidence of answered questions",
    buckets=[i / 10 for i in range(11)],
)
SAFETY_FILTER_HITS = Counter(
    "blinder_safety_filter_hits_total", "Sentences dropped by the 'safe' filter before speaking", ["language"]
)
LLM_TOKENS = Counter("blinder_llm_tokens_total", "Claude tokens", ["model", "kind"])

FRAMES_RECEIVED = Counter(
    "blinder_frames_received_total", "Frames looked at by the ingest picker", ["source"]
)
FRAMES_KEPT = Counter("blinder_frames_kept_total", "Frames kept by the picker", ["source"])
FRAMES_REJECTED = Counter("blinder_frames_rejected_total", "Frames rejected by the picker", ["reason"])
FACES_BLURRED = Counter("blinder_server_faces_blurred_total", "Faces blurred by the server-side guard")
INGEST_STEP_SECONDS = Histogram(
    "blinder_ingest_step_seconds", "Time per ingest step", ["step"], buckets=_STEP_BUCKETS
)

WORKER_SECONDS = Histogram(
    "blinder_worker_seconds", "Time to process one frame", ["worker"], buckets=_STEP_BUCKETS
)
WORKER_FRAMES = Counter("blinder_worker_frames_total", "Frames processed by workers", ["worker", "outcome"])

CLEANUP_DELETED = Counter("blinder_cleanup_deleted_total", "Frames deleted by the retention job")
CLEANUP_SECONDS = Histogram("blinder_cleanup_seconds", "Duration of a cleanup run", buckets=_STEP_BUCKETS)
STORED_FRAMES = Gauge("blinder_stored_frames", "Frames currently stored")
OLDEST_FRAME_AGE = Gauge("blinder_oldest_frame_age_seconds", "Age of the oldest stored frame")

WS_CLIENTS = Gauge("blinder_ws_clients", "Dashboard WebSocket clients connected")


def serve_metrics(port: int) -> None:
    """Expose /metrics on its own port (worker processes have no HTTP server)."""
    if port > 0:
        start_http_server(port)


def _start_at_zero() -> None:
    """Create the label sets up front, so dashboards show an explicit 0 instead of "No data"
    (e.g. "'safe' filter hits: 0" is the claim we want to be able to point at)."""
    for language in ("en", "fr", "ar"):
        SAFETY_FILTER_HITS.labels(language=language)
        for outcome in ("answered", "not_sure", "error"):
            ASK_TOTAL.labels(language=language, outcome=outcome)
    for reason in ("dark", "blurry", "repeat"):
        FRAMES_REJECTED.labels(reason=reason)


_start_at_zero()
