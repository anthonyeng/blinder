"""Cloud mode with ElevenLabs (ELEVENLABS_API_KEY set on Render): the answers and the fixed phrases
in the server's voice, without wasting the free plan's 10,000 characters a month.

Only a fake ElevenLabs (httpx.MockTransport): the real API is never called.
"""

from __future__ import annotations

import asyncio
import json
from pathlib import Path
from typing import Any

import httpx
import pytest
from pydantic import SecretStr

from blinder.api.app import warms_voice_at_start
from blinder.config import Settings
from blinder.i18n import phrase
from blinder.tts.elevenlabs import (
    PAUSE_FAILED_SECONDS,
    PAUSE_RATE_LIMITED_SECONDS,
    PAUSE_REFUSED_SECONDS,
    ElevenLabs,
    TTSError,
)
from tests.test_cloud_mode import add_frame, cloud, cloud_settings  # noqa: F401 - fixtures

PCM = b"\x05\x00" * 200


class FakeElevenLabsAPI:
    """Answers like ElevenLabs' TTS endpoint; `status`/`body` make it refuse."""

    def __init__(self) -> None:
        self.calls: list[dict[str, Any]] = []
        self.status = 200
        self.body = b""

    def __call__(self, request: httpx.Request) -> httpx.Response:
        self.calls.append(json.loads(request.content))
        if self.status != 200:
            return httpx.Response(self.status, content=self.body)
        return httpx.Response(200, content=PCM)


async def voice(settings: Settings, api: FakeElevenLabsAPI) -> ElevenLabs:
    tts = ElevenLabs(settings)
    await tts.close()  # never the real API
    tts._http = httpx.AsyncClient(base_url="https://elevenlabs.test", transport=httpx.MockTransport(api))
    return tts


def voiced(tmp_path: Path) -> Settings:
    return cloud_settings(tmp_path, elevenlabs_api_key=SecretStr("el-test-key"), storage_backend="local")


def test_cloud_speaks_with_a_key_but_never_warms_the_cache_at_start(tmp_path: Path) -> None:
    s = voiced(tmp_path)
    assert s.tts_enabled and s.elevenlabs_api_key is not None
    assert not warms_voice_at_start(s, tts_on=True)  # Render's disk is wiped at every deploy
    full = Settings(_env_file=None, mode="full", elevenlabs_api_key=SecretStr("k"))  # type: ignore[call-arg]
    assert warms_voice_at_start(full, tts_on=True) and not warms_voice_at_start(full, tts_on=False)


async def test_a_fixed_phrase_is_recorded_once_on_first_use(tmp_path: Path) -> None:
    api = FakeElevenLabsAPI()
    tts = await voice(voiced(tmp_path), api)
    assert api.calls == []  # nothing at start
    # Two phones ask at the same moment: one recording, both get it.
    a, b = await asyncio.gather(tts.cached_phrase("ready", "en"), tts.cached_phrase("ready", "en"))
    assert a == b == PCM and len(api.calls) == 1
    assert api.calls[0]["text"] == phrase("ready", "en") and api.calls[0]["language_code"] == "en"
    assert await tts.cached_phrase("ready", "en") == PCM and len(api.calls) == 1  # memory
    await tts.close()
    again = await voice(voiced(tmp_path), api)  # same process disk (until the next deploy)
    assert await again.cached_phrase("ready", "en") == PCM and len(api.calls) == 1
    await again.close()


@pytest.mark.parametrize(
    ("status", "body", "pause"),
    [
        (
            401,
            b'{"detail":{"status":"quota_exceeded","message":"This request exceeds your quota"}}',
            PAUSE_REFUSED_SECONDS,
        ),
        (401, b'{"detail":{"status":"invalid_api_key"}}', PAUSE_REFUSED_SECONDS),
        (429, b'{"detail":{"status":"too_many_concurrent_requests"}}', PAUSE_RATE_LIMITED_SECONDS),
        (500, b"oops", PAUSE_FAILED_SECONDS),
    ],
)
async def test_a_refusal_pauses_the_voice_without_retrying(
    tmp_path: Path, status: int, body: bytes, pause: float, monkeypatch: pytest.MonkeyPatch
) -> None:
    api = FakeElevenLabsAPI()
    api.status, api.body = status, body
    tts = await voice(voiced(tmp_path), api)
    with pytest.raises(TTSError):
        await tts.synthesize("Hello there.", "en")
    assert len(api.calls) == 1
    assert not tts.available and tts.paused  # every answer is text only now: the phone speaks
    # No loop: neither answers nor phrases call ElevenLabs while it is paused.
    with pytest.raises(TTSError, match="paused"):
        await tts.synthesize("Second answer.", "en")
    assert await tts.cached_phrase("not_sure", "fr") is None
    assert len(api.calls) == 1
    # After the pause it tries again (once).
    import blinder.tts.elevenlabs as el

    now = el.time.monotonic()
    monkeypatch.setattr(el.time, "monotonic", lambda: now + pause + 1)
    api.status = 200
    assert tts.available and await tts.cached_phrase("not_sure", "fr") == PCM
    assert len(api.calls) == 2
    await tts.close()


async def test_a_network_failure_also_pauses(tmp_path: Path) -> None:
    def down(request: httpx.Request) -> httpx.Response:
        raise httpx.ConnectError("no route", request=request)

    tts = ElevenLabs(voiced(tmp_path))
    await tts.close()
    tts._http = httpx.AsyncClient(base_url="https://elevenlabs.test", transport=httpx.MockTransport(down))
    with pytest.raises(httpx.ConnectError):
        await tts.synthesize("Hello.", "en")
    assert tts.paused and not tts.available
    await tts.close()


# ---------------------------------------------------------------- /api/ask streams audio (PostgreSQL)
@pytest.mark.integration
async def test_cloud_answers_stream_the_server_voice(cloud: Any, add_frame: Any, tmp_path: Path) -> None:  # noqa: F811
    """The cloud pipeline with a key: the same NDJSON audio events as full mode; after a quota
    refusal the next answer is text only (meta.tts false), with no ElevenLabs call."""
    from blinder.ask.pipeline import AskPipeline, AskRequest
    from blinder.ask.safety import default_filter
    from blinder.ask.timepick import TimeRetriever
    from blinder.bus.memory import MemoryBus
    from tests.conftest import TEST_ACCOUNT

    api = FakeElevenLabsAPI()
    tts = await voice(voiced(tmp_path), api)
    pipeline = AskPipeline(
        voiced(tmp_path),
        cloud.db,
        TimeRetriever(cloud.db),
        cloud.images,
        cloud.llm,
        tts,
        MemoryBus(),
        default_filter(),  # type: ignore[arg-type]
    )
    await add_frame(2)

    async def ask(question: str) -> list[dict[str, Any]]:
        req = AskRequest(question=question, language="en", user_id=TEST_ACCOUNT, audio=True)
        return [e async for e in pipeline.run(req)]

    events = await ask("What is in front of me?")
    assert events[0]["type"] == "meta" and events[0]["tts"] is True
    assert any(e["type"] == "audio" for e in events) and len(api.calls) >= 1

    api.status, api.body = 401, b'{"detail":{"status":"quota_exceeded"}}'
    calls = len(api.calls)
    await ask("And now?")  # refused mid-answer: the phone speaks the rest (tts_unavailable)
    assert tts.paused
    calls = len(api.calls)
    events = await ask("What about now?")
    assert events[0]["tts"] is False and not any(e["type"] == "audio" for e in events)
    assert len(api.calls) == calls
    await tts.close()
