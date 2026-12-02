"""Fixed phrases in the server's voice: the ElevenLabs voice and style the answers are spoken in.

The phone plays them as they come ("Blinder is ready." after "Hey Siri, open Blinder"). When the
server has no voice it answers 204, and the phone says the phrase with its own voice.
"""

from __future__ import annotations

from fastapi import APIRouter, HTTPException, Query, Response, status

from blinder.api.deps import DeviceAuth, ServicesDep, rate_limit
from blinder.i18n import all_phrases, normalize_language
from blinder.tts.elevenlabs import wav_bytes

router = APIRouter(prefix="/api")


@router.get(
    "/tts/phrase",
    response_class=Response,
    responses={
        200: {"content": {"audio/wav": {}}, "description": "16-bit mono PCM at 22 050 Hz in a WAV header"},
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
