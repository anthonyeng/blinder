"""Lines in the server's voice: the ElevenLabs voice and style the answers are spoken in.

- GET /api/tts/phrase: a fixed phrase ("Blinder is ready." after "Hey Siri, open Blinder"). When the
  server has no voice it answers 204, and the phone says the phrase with its own voice.
- POST /api/tts/say: any line the phone would otherwise say with its own voice (warnings, colours,
  reading, messages...). Same WAV. The "safe" filter runs first, each line is recorded once (memory
  LRU + data dir), and 503 with a `code` tells the phone to use its own voice instead.
"""

from __future__ import annotations

import httpx
from fastapi import APIRouter, HTTPException, Query, Response, status
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field

from blinder.api.deps import DeviceAuth, ServicesDep, rate_limit
from blinder.ask.sentences import split_all
from blinder.i18n import all_phrases, normalize_language
from blinder.logs import get_logger
from blinder.tts.elevenlabs import SAY_MAX_CHARS, TTSError, wav_bytes

router = APIRouter(prefix="/api")
log = get_logger(__name__)

_WAV = {"content": {"audio/wav": {}}, "description": "16-bit mono PCM at 22 050 Hz in a WAV header"}


@router.get(
    "/tts/phrase",
    response_class=Response,
    responses={
        200: _WAV,
        204: {"description": "the server has no voice (no ElevenLabs key): the phone says it itself"},
    },
)
async def tts_phrase(
    who: DeviceAuth,
    services: ServicesDep,
    key: str = Query(..., max_length=64, description="a key of shared/phrases.json, e.g. ready"),
    language: str = Query("en", max_length=16),
) -> Response:
    rate_limit(services, "tts_phrase", str(who.device_id), per_minute=30)
    if key not in all_phrases():  # only the fixed sentences, never free text
        raise HTTPException(status.HTTP_404_NOT_FOUND, "no such phrase")
    lang = normalize_language(language)
    if lang is None:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_CONTENT, "language must be en, fr or ar")
    if not services.pipeline.tts_on:
        return Response(status_code=status.HTTP_204_NO_CONTENT)
    pcm = await services.tts.cached_phrase(key, lang)  # recorded once, then memory or disk
    if not pcm:
        if not services.pipeline.tts_on:  # ElevenLabs refused (key, quota, limit): the voice pauses
            return Response(status_code=status.HTTP_204_NO_CONTENT)
        raise HTTPException(status.HTTP_503_SERVICE_UNAVAILABLE, "the server voice could not say it")
    return Response(wav_bytes(pcm), media_type="audio/wav", headers={"Cache-Control": "no-store"})


class SayBody(BaseModel):
    text: str = Field(..., min_length=1, max_length=SAY_MAX_CHARS)
    language: str = Field("en", max_length=16)


def _no_voice(code: str, detail: str, retry_after: int | None = None) -> JSONResponse:
    """503 + a code the phone reads: speak this line (and the rest of the utterance) itself."""
    headers = {"Retry-After": str(retry_after)} if retry_after else None
    return JSONResponse(
        {"detail": detail, "code": code}, status_code=status.HTTP_503_SERVICE_UNAVAILABLE, headers=headers
    )


@router.post(
    "/tts/say",
    response_class=Response,
    responses={
        200: _WAV,
        422: {"description": 'text empty or over 500 characters, bad language, or code "filtered"'},
        503: {"description": "code voice_off | voice_paused | voice_budget | voice_failed: the phone speaks"},
    },
)
async def tts_say(body: SayBody, who: DeviceAuth, services: ServicesDep) -> Response:
    account = str(who.user_id or who.device_id)
    rate_limit(services, "tts_say", account, per_minute=services.settings.tts_say_per_minute)
    lang = normalize_language(body.language)
    if lang is None:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_CONTENT, "language must be en, fr or ar")
    text = body.text.strip()
    if not text:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_CONTENT, "text is empty")
    # The same "safe" filter as /api/ask: a sentence that says safe / clear / you can go is dropped.
    sentences = split_all(text)
    kept = [sentence for sentence in sentences if not services.safety.is_blocked(sentence)]
    if not kept:
        return JSONResponse(
            {"detail": "nothing left to say after the safe filter", "code": "filtered"},
            status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
        )
    if len(kept) < len(sentences):
        log.warning("tts.say_filtered", dropped=len(sentences) - len(kept))
        text = " ".join(kept)

    tts = services.tts
    if not services.settings.tts_enabled:
        return _no_voice("voice_off", "the server has no voice: the phone speaks")
    audio = tts.cached_say(text, lang)  # recorded before: no characters, even while paused
    if audio is None:
        if not tts.available:
            return _no_voice("voice_paused", "the ElevenLabs voice is paused", tts.paused_seconds or 60)
        budget = services.settings.tts_say_chars_per_hour
        if budget > 0 and not services.limiter.allow(
            "tts_say_chars", account, per_minute=budget / 60.0, burst=float(budget), cost=float(len(text))
        ):
            return _no_voice("voice_budget", "this hour's new characters are used up", 600)
        try:
            audio = await tts.say(text, lang, user_id=who.user_id)
        except (TTSError, httpx.HTTPError) as exc:
            log.warning("tts.say_failed", error=str(exc)[:200], paused=tts.paused)
            if tts.paused:
                return _no_voice("voice_paused", "the ElevenLabs voice is paused", tts.paused_seconds or 60)
            return _no_voice("voice_failed", "the server voice could not say it")
    headers = {"Cache-Control": "no-store", "X-Blinder-Voice": tts.voice_tag}
    return Response(wav_bytes(audio), media_type="audio/wav", headers=headers)
