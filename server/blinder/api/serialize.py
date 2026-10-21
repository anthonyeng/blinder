"""Database rows -> the JSON shapes in docs/API.md."""

from __future__ import annotations

import uuid
from datetime import UTC, datetime, timedelta
from typing import Any

from blinder.db.models import Alert, Frame, Question


def iso(dt: datetime | None) -> str | None:
    if dt is None:
        return None
    return dt.astimezone(UTC).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def frame_json(frame: Frame, retention_seconds: int) -> dict[str, Any]:
    return {
        "id": str(frame.id),
        "session_id": frame.session_id,
        "captured_at": iso(frame.captured_at),
        "expires_at": iso(frame.captured_at + timedelta(seconds=retention_seconds)),
        "image_url": f"/api/frames/{frame.id}/image",
        "ocr_text": frame.ocr_text,
        "ocr_confidence": frame.ocr_confidence,
        "ocr_lines": frame.ocr_lines,
        "objects": frame.objects,
        "sharpness": frame.sharpness,
        "brightness": frame.brightness,
        "novelty": frame.novelty,
        "enhanced": frame.enhanced,
        "faces_blurred": frame.faces_blurred,
        "ready": frame.ready_at is not None,
    }


def question_json(q: Question, existing: dict[uuid.UUID, datetime]) -> dict[str, Any]:
    """`existing`: frame id -> captured_at for the frames that are still stored."""
    return {
        "id": str(q.id),
        "asked_at": iso(q.asked_at),
        "language": q.language,
        "question": q.question,
        "answer": q.answer,
        "intent": q.intent,
        "frame_ids": [str(i) for i in q.frame_ids],
        "frames": [
            {"id": str(i), "captured_at": iso(existing[i]), "image_url": f"/api/frames/{i}/image"}
            for i in q.frame_ids
            if i in existing
        ],
        "confidence": q.confidence,
        "said_not_sure": q.said_not_sure,
        "model_used": q.model_used,
        "latency_ms": q.latency_ms,
        "client_timing": q.client_timing,
        "safety_hits": q.safety_hits,
        "signals": q.signals,
        "error": q.error,
    }


def alert_json(alert: Alert) -> dict[str, Any]:
    return {
        "id": str(alert.id),
        "kind": alert.kind,
        "confidence": alert.confidence,
        "box": alert.box,
        "at": iso(alert.at),
    }
