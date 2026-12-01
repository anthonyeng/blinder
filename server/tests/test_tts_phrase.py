"""GET /api/tts/phrase: a fixed phrase in the server's voice, which the phone plays as it is
("Blinder is ready." after "Hey Siri, open Blinder"), and 204 when the server has no voice.

Fake TTS only: ElevenLabs is never called (the free plan has 10k characters a month).
"""

from __future__ import annotations

import io
import json
import wave
from collections.abc import AsyncIterator
from typing import Any

import httpx
import pytest

from blinder.api.app import create_app
from blinder.config import LANGUAGES, Settings
from blinder.i18n import phrase
from blinder.tts.elevenlabs import CACHED_PHRASES, SAMPLE_RATE, ElevenLabs, wav_bytes
from tests.conftest import TEST_EMAIL, TEST_PASSWORD

FAKE_PCM = b"\x03\x00" * 3000  # what conftest.FakeTTS.cached_phrase returns


def read_wav(data: bytes) -> tuple[tuple[int, int, int], bytes]:
    with wave.open(io.BytesIO(data)) as clip:
        shape = (clip.getnchannels(), clip.getsampwidth(), clip.getframerate())
        return shape, clip.readframes(clip.getnframes())


# ---------------------------------------------------------------------- unit (no database)
def test_ready_is_a_fixed_phrase_recorded_at_start() -> None:
    assert phrase("ready", "en") == "Blinder is ready."
    assert phrase("ready", "fr") == "Blinder est prêt."
    assert phrase("ready", "ar") == "Blinder جاهز."
    assert "ready" in CACHED_PHRASES


def test_wav_wraps_the_pcm_unchanged() -> None:
    pcm = bytes(range(256)) * 8
    data = wav_bytes(pcm)
    assert data[:4] == b"RIFF" and data[8:12] == b"WAVE"
    assert len(data) == 44 + len(pcm)  # the plain 44-byte header, nothing else
    assert read_wav(data) == ((1, 2, SAMPLE_RATE), pcm)


async def test_warm_cache_records_ready_once_per_language(settings: Settings) -> None:
    """The real ElevenLabs class against a fake HTTP transport: "ready" is recorded at start in
    every language, then comes from the cache without another call."""
    sent: list[dict[str, Any]] = []

    def fake_elevenlabs(request: httpx.Request) -> httpx.Response:
        sent.append(json.loads(request.content))
        return httpx.Response(200, content=b"\x05\x00" * 100)

    async def with_fake_api() -> ElevenLabs:
        tts = ElevenLabs(settings)
        await tts.close()  # never the real API
        tts._http = httpx.AsyncClient(
            base_url="https://elevenlabs.test", transport=httpx.MockTransport(fake_elevenlabs)
        )
        return tts

    first = await with_fake_api()
    await first.warm_cache()
    await first.close()
    said = {(body["language_code"], body["text"]) for body in sent}
    assert {(lang, phrase("ready", lang)) for lang in LANGUAGES} <= said
    assert len(sent) == len(CACHED_PHRASES) * len(LANGUAGES)

    restarted = await with_fake_api()  # the next start finds every phrase on disk
    await restarted.warm_cache()
    assert await restarted.cached_phrase("ready", "ar") == b"\x05\x00" * 100
    await restarted.close()
    assert len(sent) == len(CACHED_PHRASES) * len(LANGUAGES)


# ---------------------------------------------------------------------- the route (PostgreSQL)
@pytest.fixture
async def client(services: Any) -> AsyncIterator[httpx.AsyncClient]:
    app = create_app(services.settings, services=services)
    async with app.router.lifespan_context(app):
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as c:
            yield c


@pytest.fixture
def asked(services: Any, monkeypatch: pytest.MonkeyPatch) -> list[tuple[str, str]]:
    """Which (key, language) the route asked the fake TTS for."""
    calls: list[tuple[str, str]] = []
    original = services.tts.cached_phrase

    async def recording(key: str, language: str) -> bytes | None:
        calls.append((key, language))
        result: bytes | None = await original(key, language)
        return result

    monkeypatch.setattr(services.tts, "cached_phrase", recording)
    return calls


async def phone(client: httpx.AsyncClient) -> dict[str, str]:
    body = {"email": TEST_EMAIL, "password": TEST_PASSWORD, "device_name": "iPhone 15"}
    r = await client.post("/api/account/signin", json=body)
    assert r.status_code == 200, r.text
    return {"Authorization": f"Bearer {r.json()['token']}"}


@pytest.mark.integration
async def test_ready_comes_as_a_wav_in_the_server_voice(
    client: httpx.AsyncClient, asked: list[tuple[str, str]]
) -> None:
    headers = await phone(client)
    for language, expected in (("fr", "fr"), ("ar", "ar"), ("en-US", "en")):
        params = {"key": "ready", "language": language}
        r = await client.get("/api/tts/phrase", params=params, headers=headers)
        assert r.status_code == 200, r.text
        assert r.headers["content-type"] == "audio/wav"
        assert r.headers["cache-control"] == "no-store"
        assert read_wav(r.content) == ((1, 2, SAMPLE_RATE), FAKE_PCM)
        assert asked[-1] == ("ready", expected)


@pytest.mark.integration
async def test_no_server_voice_is_204_so_the_phone_says_it(
    client: httpx.AsyncClient, services: Any, asked: list[tuple[str, str]]
) -> None:
    headers = await phone(client)
    services.tts.available = False  # no ElevenLabs key
    r = await client.get("/api/tts/phrase", params={"key": "ready", "language": "en"}, headers=headers)
    assert r.status_code == 204
    assert r.content == b""
    assert asked == []


@pytest.mark.integration
async def test_only_fixed_phrases_signed_in_phones_and_our_languages(
    client: httpx.AsyncClient, asked: list[tuple[str, str]]
) -> None:
    headers = await phone(client)
    url = "/api/tts/phrase"
    assert (await client.get(url, params={"key": "ready", "language": "en"})).status_code == 401
    for key in ("hello", "_comment", "Blinder is ready."):
        r = await client.get(url, params={"key": key, "language": "en"}, headers=headers)
        assert r.status_code == 404, key
        assert r.json() == {"detail": "no such phrase"}
    for params in ({"key": "ready", "language": "de"}, {"language": "en"}):
        assert (await client.get(url, params=params, headers=headers)).status_code == 422, params
    assert (await client.get(url, params={"key": "not_sure"}, headers=headers)).status_code == 200  # en
    assert asked == [("not_sure", "en")]


@pytest.mark.integration
async def test_elevenlabs_failing_is_503(
    client: httpx.AsyncClient, services: Any, monkeypatch: pytest.MonkeyPatch
) -> None:
    headers = await phone(client)

    async def nothing(key: str, language: str) -> None:
        return None

    monkeypatch.setattr(services.tts, "cached_phrase", nothing)
    r = await client.get("/api/tts/phrase", params={"key": "ready", "language": "en"}, headers=headers)
    assert r.status_code == 503
