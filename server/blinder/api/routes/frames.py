"""Frames: HTTP upload (lite mode / fallback) and the timeline API for the dashboard."""

from __future__ import annotations

import io
import re
import uuid
import warnings
from datetime import UTC, datetime
from typing import Any

import cv2
import numpy as np
from fastapi import APIRouter, File, Form, HTTPException, Query, Response, UploadFile, status
from PIL import Image
from sqlalchemy import func, select

from blinder.api.deps import Admin, DeviceAuth, ServicesDep, rate_limit
from blinder.api.serialize import frame_json, iso
from blinder.db.models import Frame

router = APIRouter(prefix="/api")

MAX_IMAGE_BYTES = 2 * 1024 * 1024
# A few hundred bytes of JPEG can claim 30000 x 30000 pixels (2.7 GB to decode); frames are 1080p.
MAX_IMAGE_PIXELS = 4096 * 4096
_SESSION = re.compile(r"^[A-Za-z0-9_.:\-]{1,96}$")


def _parse_time(value: str | None, field: str) -> datetime | None:
    if not value:
        return None
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError as exc:
        raise HTTPException(
            status.HTTP_422_UNPROCESSABLE_CONTENT, f"{field} must be an ISO 8601 time"
        ) from exc
    return parsed if parsed.tzinfo else parsed.replace(tzinfo=UTC)


def _pixels(data: bytes) -> int:
    """Width x height from the image header (0 when Pillow cannot read one: cv2 decides then)."""
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", Image.DecompressionBombWarning)
            with Image.open(io.BytesIO(data)) as header:
                return int(header.width * header.height)
    except Image.DecompressionBombError:
        return MAX_IMAGE_PIXELS + 1
    except Exception:
        return 0


def _optional_float(value: str | None) -> float | None:
    try:
        return float(value) if value not in (None, "") else None
    except ValueError:
        return None


@router.post("/frames", status_code=status.HTTP_202_ACCEPTED)
async def upload_frame(
    who: DeviceAuth,
    services: ServicesDep,
    image: UploadFile = File(...),
    captured_at: str | None = Form(None),
    session_id: str = Form(...),
    sharpness: str | None = Form(None),
    brightness: str | None = Form(None),
    novelty: str | None = Form(None),
) -> dict[str, Any]:
    rate_limit(services, "frames", str(who.device_id), per_minute=600, burst=30)
    if not _SESSION.match(session_id):
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_CONTENT, "bad session_id")
    data = await image.read(MAX_IMAGE_BYTES + 1)
    if len(data) > MAX_IMAGE_BYTES:
        raise HTTPException(status.HTTP_413_REQUEST_ENTITY_TOO_LARGE, "image larger than 2 MB")
    if not data.startswith(b"\xff\xd8\xff"):
        raise HTTPException(status.HTTP_415_UNSUPPORTED_MEDIA_TYPE, "image must be a JPEG")
    if _pixels(data) > MAX_IMAGE_PIXELS:  # from the header, before anything is decoded
        raise HTTPException(status.HTTP_413_CONTENT_TOO_LARGE, "image larger than 4096 x 4096")
    bgr = cv2.imdecode(np.frombuffer(data, dtype=np.uint8), cv2.IMREAD_COLOR)
    if bgr is None:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_CONTENT, "could not decode the JPEG")

    when = _parse_time(captured_at, "captured_at") or datetime.now(UTC)
    now = datetime.now(UTC)
    if abs((now - when).total_seconds()) > 120:
        when = now  # phone clock is off: trust the server clock
    phone_scores = {
        k: v
        for k, v in {
            "sharpness": _optional_float(sharpness),
            "brightness": _optional_float(brightness),
            "novelty": _optional_float(novelty),
        }.items()
        if v is not None
    } or None
    assert who.user_id is not None
    verdict, stored = await services.ingest.offer(
        bgr, when, session_id, phone_scores, source="http", user_id=who.user_id, device_id=who.device_id
    )
    return {"accepted": True, "kept": verdict == "candidate", "frame_id": str(stored) if stored else None}


@router.get("/frames")
async def list_frames(
    _: Admin,
    services: ServicesDep,
    limit: int = Query(50, ge=1, le=200),
    before: str | None = None,
    since: str | None = None,
    q: str | None = Query(None, max_length=200),
    user_id: uuid.UUID | None = None,
) -> dict[str, Any]:
    stmt = select(Frame).order_by(Frame.captured_at.desc()).limit(limit)
    if user_id is not None:
        stmt = stmt.where(Frame.user_id == user_id)
    if (b := _parse_time(before, "before")) is not None:
        stmt = stmt.where(Frame.captured_at < b)
    if (sn := _parse_time(since, "since")) is not None:
        stmt = stmt.where(Frame.captured_at >= sn)
    if q and q.strip():
        text = q.strip()
        stmt = stmt.where(
            Frame.ocr_tsv.op("@@")(func.websearch_to_tsquery("blinder_multi", text))
            | Frame.ocr_text.ilike(f"%{text.replace('%', '').replace('_', '')}%")
        )
    async with services.db.session() as s:
        frames = (await s.execute(stmt)).scalars().all()
    retention = services.settings.retention_seconds
    return {
        "items": [frame_json(f, retention) for f in frames],
        "next_before": iso(frames[-1].captured_at) if len(frames) == limit else None,
    }


@router.get("/frames/{frame_id}")
async def get_frame(frame_id: uuid.UUID, _: Admin, services: ServicesDep) -> dict[str, Any]:
    async with services.db.session() as s:
        frame = (await s.execute(select(Frame).where(Frame.id == frame_id))).scalar_one_or_none()
    if frame is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "frame not found (it may have been deleted)")
    return frame_json(frame, services.settings.retention_seconds)


@router.get("/frames/{frame_id}/image")
async def frame_image(frame_id: uuid.UUID, _: Admin, services: ServicesDep) -> Response:
    async with services.db.session() as s:
        key = (await s.execute(select(Frame.image_key).where(Frame.id == frame_id))).scalar_one_or_none()
    data = await services.images.get(key) if key else None
    if data is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "image not found (it may have been deleted)")
    return Response(data, media_type="image/jpeg", headers={"Cache-Control": "private, max-age=300"})
