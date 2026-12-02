"""Describing a photo someone sent (docs/API.md "Describing a photo").

The phone shares a picture it received (WhatsApp, Photos, the clipboard) and gets back the
same NDJSON stream as POST /api/ask: text sentences that passed the safe filter, and their
audio. The picture is described and forgotten: it is never stored, logged or saved as a question.
"""

from __future__ import annotations

import asyncio
import json
import time
from collections.abc import AsyncIterator

from fastapi import APIRouter, File, Form, HTTPException, Request, UploadFile, status
from fastapi.responses import StreamingResponse

from blinder.api.deps import AnyAuth, ServicesDep, client_ip, rate_limit
from blinder.ask.describe import (
    MAX_IMAGE_BYTES,
    SOURCES,
    DescribeRequest,
    NotAnImage,
    PhotoDescriber,
    prepare_image,
)
from blinder.ask.pipeline import _ms
from blinder.i18n import normalize_language
from blinder.logs import get_logger

router = APIRouter(prefix="/api")
log = get_logger(__name__)

_TRUE = frozenset({"true", "1", "yes", "on"})
_FALSE = frozenset({"false", "0", "no", "off"})


def _flag(value: str | None) -> bool:
    """`audio`, true when missing. (FastAPI reads a missing multipart bool as false, like an
    unticked HTML checkbox, so the form field is parsed here.)"""
    text = (value or "true").strip().lower()
    if text in _TRUE:
        return True
    if text in _FALSE:
        return False
    raise HTTPException(status.HTTP_422_UNPROCESSABLE_CONTENT, "audio must be true or false")


@router.post("/describe")
async def describe_photo(
    who: AnyAuth,
    request: Request,
    services: ServicesDep,
    image: UploadFile = File(...),
    language: str | None = Form(None),
    audio: str | None = Form(None),
    source: str | None = Form(None),
) -> StreamingResponse:
    started = time.perf_counter()
    key = str(who.device_id) if who.device_id else client_ip(request)
    rate_limit(services, "describe", key, per_minute=10, burst=5)
    speak = _flag(audio)
    data = await image.read(MAX_IMAGE_BYTES + 1)
    await image.close()
    if len(data) > MAX_IMAGE_BYTES:
        raise HTTPException(status.HTTP_413_CONTENT_TOO_LARGE, "image larger than 6 MB")
    try:
        prepared = await asyncio.to_thread(prepare_image, data)
    except NotAnImage as exc:
        log.info("describe.not_an_image", bytes=len(data), error=str(exc))
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_CONTENT, "image could not be decoded") from exc
    req = DescribeRequest(
        image=prepared,
        language=normalize_language(language) or "en",
        audio=speak,
        source=source if source in SOURCES else "other",
        upload_bytes=len(data),
        image_ms=_ms(started),
        started=started,
    )
    del data  # only the shrunken copy for Claude lives on, and only until the answer is done
    describer = PhotoDescriber(services.settings, services.llm, services.tts, services.safety)

    async def ndjson() -> AsyncIterator[bytes]:
        async for event in describer.run(req):
            yield (json.dumps(event, ensure_ascii=False, separators=(",", ":")) + "\n").encode()

    return StreamingResponse(
        ndjson(),
        media_type="application/x-ndjson",
        headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"},
    )
