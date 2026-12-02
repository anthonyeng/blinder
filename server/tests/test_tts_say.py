"""POST /api/tts/say: any line the phone would say itself, in the server's ElevenLabs voice.

The real ElevenLabs class runs against a fake HTTP transport: 0 real characters are ever sent
(the free plan has 10k characters a month).
"""

from __future__ import annotations

import io
import json
import time
import wave
from collections.abc import AsyncIterator
from typing import Any

import httpx
import pytest

from blinder.api.app import create_app
from blinder.api.security import RateLimiter
from blinder.config import Settings
from blinder.tts import elevenlabs as el
from blinder.tts.elevenlabs import SAMPLE_RATE, ElevenLabs, TTSError
from tests.conftest import TEST_EMAIL, TEST_PASSWORD


class FakeApi:
    """Stands in for api.elevenlabs.io: records what was sent, answers PCM or a refusal."""

    def __init__(self) -> None:
        self.sent: list[dict[str, Any]] = []
        self.status = 200

    def __call__(self, request: httpx.Request) -> httpx.Response:
        body = json.loads(request.content)
        self.sent.append(body)
        if self.status != 200:
            return httpx.Response(self.status, json={"detail": {"status": "quota_exceeded"}})
        return httpx.Response(200, content=b"\x07\x00" * (40 + len(body["text"])))


async def real_tts(settings: Settings, api: FakeApi) -> ElevenLabs:
    tts = ElevenLabs(settings)
    await tts.close()  # never the real API
    tts._http = httpx.AsyncClient(base_url="https://elevenlabs.test", transport=httpx.MockTransport(api))
    return tts


@pytest.fixture
def usage(monkeypatch: pytest.MonkeyPatch) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    monkeypatch.setattr(el, "record_ai_usage", lambda **kw: rows.append(kw))
    return rows


def read_wav(data: bytes) -> tuple[tuple[int, int, int], bytes]:
    with wave.open(io.BytesIO(data)) as clip:
        return (clip.getnchannels(), clip.getsampwidth(), clip.getframerate()), clip.readframes(
            clip.getnframes()
        )


# ---------------------------------------------------------------------- unit (no database)
async def test_a_line_is_recorded_once_then_comes_from_memory_and_disk(
    settings: Settings, usage: list[dict[str, Any]]
) -> None:
    api = FakeApi()
    tts = await real_tts(settings, api)
    line = "Door, about 1 metre ahead."
    first = await tts.say(line, "en")
    assert await tts.say(line, "en") == first  # memory
    assert len(api.sent) == 1
    assert api.sent[0]["text"] == line and api.sent[0]["language_code"] == "en"
    assert api.sent[0]["voice_settings"] == tts.voice_settings
    # Counted like the other ElevenLabs calls, once, with its characters
    assert [(u["purpose"], u["characters"], u["ok"]) for u in usage] == [("say", len(line), True)]
    await tts.close()

    restarted = await real_tts(settings, api)  # a new process finds it on disk
    assert restarted.cached_say(line, "en") == first
    assert await restarted.say(line, "en") == first
    assert len(api.sent) == 1 and len(usage) == 1
    # Another language, or another voice style, is another recording
    await restarted.say(line, "fr")
    restarted.voice_settings = {**restarted.voice_settings, "speed": 1.1}
    assert restarted.cached_say(line, "en") is None
    await restarted.close()
    assert len(api.sent) == 2


async def test_memory_is_a_bounded_lru(settings: Settings, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(el, "SAY_MEMORY_BYTES", 300)
    tts = await real_tts(settings, FakeApi())
    for name in ("a", "b", "c"):  # 82 bytes each: all fit
        await tts.say(name, "en")
    tts.cached_say("a", "en")  # "a" is now the most recent
    long = "d" * 56  # 192 bytes: "b" then "c" (least recently used) leave memory
    await tts.say(long, "en")
    assert list(tts._say_memory) == [tts._say_path(t, "en").name for t in ("a", long)]
    assert tts._say_memory_bytes <= 300
    await tts.close()


async def test_a_refusal_pauses_the_voice_and_cached_lines_still_play(
    settings: Settings, usage: list[dict[str, Any]]
) -> None:
    api = FakeApi()
    tts = await real_tts(settings, api)
    known = await tts.say("Car.", "en")
    api.status = 401  # quota used up
    with pytest.raises(TTSError):
        await tts.say("Stairs.", "en")
    assert tts.paused and tts.paused_seconds > 3000
    assert await tts.say("Car.", "en") == known  # no call: from the cache
    with pytest.raises(TTSError):  # no call either: paused
        await tts.say("Stairs going down.", "en")
    assert len(api.sent) == 2
    assert [u["ok"] for u in usage] == [True, False]
    await tts.close()


def test_the_limiter_can_charge_characters() -> None:
    limiter = RateLimiter()
    assert limiter.allow("chars", "me", per_minute=1, burst=100, cost=60)
    assert not limiter.allow("chars", "me", per_minute=1, burst=100, cost=60)
    assert limiter.allow("chars", "me", per_minute=1, burst=100, cost=40)


# ---------------------------------------------------------------------- the route (PostgreSQL)
@pytest.fixture
async def api() -> FakeApi:
    return FakeApi()


@pytest.fixture
async def client(services: Any, api: FakeApi, settings: Settings) -> AsyncIterator[httpx.AsyncClient]:
    services.tts = await real_tts(settings, api)
    app = create_app(services.settings, services=services)
    async with app.router.lifespan_context(app):
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as c:
            yield c
    await services.tts.close()


async def phone(client: httpx.AsyncClient) -> dict[str, str]:
    body = {"email": TEST_EMAIL, "password": TEST_PASSWORD, "device_name": "iPhone 15"}
    r = await client.post("/api/account/signin", json=body)
    assert r.status_code == 200, r.text
    return {"Authorization": f"Bearer {r.json()['token']}"}


@pytest.mark.integration
async def test_say_answers_a_wav_and_records_each_line_once(
    client: httpx.AsyncClient, services: Any, api: FakeApi, usage: list[dict[str, Any]]
) -> None:
    headers = await phone(client)
    assert (await client.post("/api/tts/say", json={"text": "Car."})).status_code == 401
    for language, expected in (("en-US", "en"), ("fr", "fr"), ("ar", "ar"), ("en", "en")):
        r = await client.post("/api/tts/say", json={"text": "Siren.", "language": language}, headers=headers)
        assert r.status_code == 200, r.text
        assert r.headers["content-type"] == "audio/wav"
        assert (
            r.headers["x-blinder-voice"] == services.tts.voice_tag and len(r.headers["x-blinder-voice"]) == 12
        )
        shape, pcm = read_wav(r.content)
        assert shape == (1, 2, SAMPLE_RATE) and pcm
        assert expected in [body["language_code"] for body in api.sent]
    assert [body["language_code"] for body in api.sent] == ["en", "fr", "ar"]  # en again: from the cache
    assert [u["characters"] for u in usage] == [6, 6, 6]
    assert all(u["user_id"] is not None for u in usage)


@pytest.mark.integration
async def test_say_checks_text_and_language(client: httpx.AsyncClient, api: FakeApi) -> None:
    headers = await phone(client)
    for body in ({"text": ""}, {"text": "   "}, {"text": "x" * 501}, {"text": "Car.", "language": "de"}):
        r = await client.post("/api/tts/say", json=body, headers=headers)
        assert r.status_code == 422, body
    assert api.sent == []


@pytest.mark.integration
async def test_say_runs_the_safe_filter(client: httpx.AsyncClient, api: FakeApi) -> None:
    headers = await phone(client)
    r = await client.post(
        "/api/tts/say", json={"text": "The road is clear and safe. A red car is parked."}, headers=headers
    )
    assert r.status_code == 200
    assert api.sent[-1]["text"] == "A red car is parked."
    r = await client.post("/api/tts/say", json={"text": "You are safe."}, headers=headers)
    assert r.status_code == 422 and r.json()["code"] == "filtered"
    assert len(api.sent) == 1


@pytest.mark.integration
async def test_say_503_codes_tell_the_phone_to_speak(
    client: httpx.AsyncClient, services: Any, api: FakeApi, monkeypatch: pytest.MonkeyPatch
) -> None:
    headers = await phone(client)
    ok = await client.post("/api/tts/say", json={"text": "Door."}, headers=headers)
    assert ok.status_code == 200

    api.status = 401  # the free plan's characters are used up
    r = await client.post("/api/tts/say", json={"text": "Stairs."}, headers=headers)
    assert r.status_code == 503 and r.json()["code"] == "voice_paused"
    assert int(r.headers["retry-after"]) > 3000
    r = await client.post("/api/tts/say", json={"text": "Step down."}, headers=headers)
    assert r.status_code == 503 and r.json()["code"] == "voice_paused"
    assert len(api.sent) == 2  # paused: no second call
    assert (await client.post("/api/tts/say", json={"text": "Door."}, headers=headers)).status_code == 200

    services.tts._paused_until = time.monotonic() - 1
    api.status = 200
    monkeypatch.setattr(services.settings, "tts_say_chars_per_hour", 10)
    r = await client.post("/api/tts/say", json={"text": "A long line over the budget."}, headers=headers)
    assert r.status_code == 503 and r.json()["code"] == "voice_budget"
    assert (await client.post("/api/tts/say", json={"text": "Door."}, headers=headers)).status_code == 200

    monkeypatch.setattr(services.settings, "elevenlabs_api_key", None)
    r = await client.post("/api/tts/say", json={"text": "Door."}, headers=headers)
    assert r.status_code == 503 and r.json()["code"] == "voice_off"
    assert len(api.sent) == 2


@pytest.mark.integration
async def test_say_is_rate_limited_per_account(
    client: httpx.AsyncClient, services: Any, monkeypatch: pytest.MonkeyPatch
) -> None:
    headers = await phone(client)
    monkeypatch.setattr(services.settings, "tts_say_per_minute", 3)
    codes = [
        (await client.post("/api/tts/say", json={"text": "Car."}, headers=headers)).status_code
        for _ in range(4)
    ]
    assert codes == [200, 200, 200, 429]
