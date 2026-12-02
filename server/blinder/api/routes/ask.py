"""Asking questions, the question history, client timings and the speech-to-text fallback."""

from __future__ import annotations

import json
import time
import uuid
from collections.abc import AsyncIterator
from datetime import UTC, datetime
from typing import Any

from fastapi import APIRouter, File, Form, HTTPException, Query, Request, Response, UploadFile, status
from fastapi.responses import StreamingResponse
from sqlalchemy import select, update

from blinder import usage
from blinder.api.deps import Admin, AnyAuth, DeviceAuth, ServicesDep, client_ip, rate_limit
from blinder.api.schemas import AskBody, ClientTimingBody
from blinder.api.serialize import iso, question_json
from blinder.ask.pipeline import AskRequest
from blinder.db.models import Frame, Question, User
from blinder.i18n import normalize_language
from blinder.logs import get_logger

router = APIRouter(prefix="/api")
log = get_logger(__name__)

MAX_AUDIO_BYTES = 5 * 1024 * 1024


@router.post("/ask")
async def ask(body: AskBody, who: AnyAuth, request: Request, services: ServicesDep) -> StreamingResponse:
    received = datetime.now(UTC)
    started = time.perf_counter()
    key = str(who.device_id) if who.device_id else client_ip(request)
    rate_limit(services, "ask", key, per_minute=30, burst=10)
    if who.kind == "device":
        user_id = who.user_id  # a phone only ever asks about its own account's camera
    elif body.user_id is None:
        raise HTTPException(
            status.HTTP_422_UNPROCESSABLE_CONTENT, "user_id: choose which account to ask about"
        )
    else:
        async with services.db.session() as s:
            if await s.get(User, body.user_id) is None:
                raise HTTPException(status.HTTP_404_NOT_FOUND, "no such account")
        user_id = body.user_id
    req = AskRequest(
        question=body.question,
        language=normalize_language(body.language),
        session_id=body.session_id,
        user_id=user_id,
        device_id=who.device_id,
        audio=body.audio,
        received_at=received,
        started=started,
    )

    async def ndjson() -> AsyncIterator[bytes]:
        usage.current_user.set(user_id)  # the AI calls of this answer are this account's (admin panel)
        async for event in services.pipeline.run(req):
            yield (json.dumps(event, ensure_ascii=False, separators=(",", ":")) + "\n").encode()

    return StreamingResponse(
        ndjson(),
        media_type="application/x-ndjson",
        headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"},
    )


@router.post("/questions/{question_id}/client-timing", status_code=status.HTTP_204_NO_CONTENT)
async def client_timing(
    question_id: uuid.UUID, body: ClientTimingBody, who: DeviceAuth, services: ServicesDep
) -> Response:
    timing = {k: v for k, v in body.model_dump().items() if v is not None}
    async with services.db.session() as s:
        result = await s.execute(
            update(Question)
            .where(Question.id == question_id, Question.device_id == who.device_id)
            .values(client_timing=timing)
        )
    if result.rowcount == 0:  # type: ignore[attr-defined]
        raise HTTPException(status.HTTP_404_NOT_FOUND, "question not found")
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.get("/questions")
async def list_questions(
    _: Admin,
    services: ServicesDep,
    limit: int = Query(50, ge=1, le=200),
    before: str | None = None,
    user_id: uuid.UUID | None = None,
) -> dict[str, Any]:
    stmt = select(Question).order_by(Question.asked_at.desc()).limit(limit)
    if user_id is not None:
        stmt = stmt.where(Question.user_id == user_id)
    if before:
        try:
            cursor = datetime.fromisoformat(before.replace("Z", "+00:00"))
        except ValueError as exc:
            raise HTTPException(status.HTTP_422_UNPROCESSABLE_CONTENT, "before must be ISO 8601") from exc
        stmt = stmt.where(Question.asked_at < cursor)
    async with services.db.session() as s:
        questions = (await s.execute(stmt)).scalars().all()
        ids = {fid for q in questions for fid in q.frame_ids}
        existing = (
            dict((await s.execute(select(Frame.id, Frame.captured_at).where(Frame.id.in_(ids)))).all())
            if ids
            else {}
        )
    return {
        "items": [question_json(q, existing) for q in questions],
        "next_before": iso(questions[-1].asked_at) if len(questions) == limit else None,
    }


@router.post("/stt")
async def speech_to_text(
    who: DeviceAuth,
    services: ServicesDep,
    audio: UploadFile = File(...),
    language: str | None = Form(None),
) -> dict[str, Any]:
    rate_limit(services, "stt", str(who.device_id), per_minute=20)
    if not services.tts.available:
        raise HTTPException(
            status.HTTP_503_SERVICE_UNAVAILABLE, "speech-to-text needs ELEVENLABS_API_KEY on the server"
        )
    data = await audio.read(MAX_AUDIO_BYTES + 1)
    if len(data) > MAX_AUDIO_BYTES:
        raise HTTPException(status.HTTP_413_REQUEST_ENTITY_TOO_LARGE, "audio larger than 5 MB")
    lang = normalize_language(language)
    usage.current_user.set(who.user_id)
    try:
        text = await services.tts.transcribe(
            data, audio.filename or "question.m4a", audio.content_type or "audio/mp4", lang
        )
    except Exception as exc:
        log.warning("stt.failed", error=str(exc)[:200])
        raise HTTPException(status.HTTP_502_BAD_GATEWAY, "speech-to-text failed") from exc
    return {"text": text, "language": lang}
