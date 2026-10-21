"""The HTTP API against docs/API.md: auth, pairing, device-only routes, ask stream, frames,
alerts, feedback consent, status. Real database, fake AI services."""

from __future__ import annotations

import json
from collections.abc import AsyncIterator
from typing import Any

import cv2
import httpx
import pytest

from blinder.api.app import create_app
from tests.test_vision import scene

pytestmark = pytest.mark.integration


@pytest.fixture
async def client(services: Any) -> AsyncIterator[httpx.AsyncClient]:
    app = create_app(services.settings, services=services)
    async with app.router.lifespan_context(app):
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as c:
            yield c


async def login(client: httpx.AsyncClient) -> None:
    r = await client.post("/api/auth/login", json={"password": "pw-for-tests"})
    assert r.status_code == 200 and "blinder_session" in r.cookies


async def pair(client: httpx.AsyncClient) -> dict[str, str]:
    await login(client)
    code = (await client.post("/api/pair/code")).json()
    client.cookies.clear()
    r = await client.post("/api/pair/claim", json={"code": code["code"], "device_name": "Test iPhone"})
    assert r.status_code == 200, r.text
    return {"Authorization": f"Bearer {r.json()['token']}"}


async def test_health(client: httpx.AsyncClient) -> None:
    assert (await client.get("/healthz")).json() == {"status": "ok"}
    ready = (await client.get("/readyz")).json()
    assert ready["checks"]["db"] is True
    assert "blinder_ask_step_seconds" in (await client.get("/metrics")).text


async def test_login_wrong_password_and_rate_limit(client: httpx.AsyncClient) -> None:
    codes = [(await client.post("/api/auth/login", json={"password": "nope"})).status_code for _ in range(6)]
    assert codes[:5] == [401] * 5 and codes[5] == 429


async def test_admin_routes_need_login(client: httpx.AsyncClient) -> None:
    for path in (
        "/api/frames",
        "/api/questions",
        "/api/status",
        "/api/devices",
        "/api/feedback",
        "/api/alerts",
    ):
        assert (await client.get(path)).status_code == 401, path
    await login(client)
    assert (await client.get("/api/auth/me")).json() == {"role": "admin"}
    assert (await client.get("/api/status")).status_code == 200


async def test_pairing_qr_and_one_time_code(client: httpx.AsyncClient) -> None:
    await login(client)
    code = (await client.post("/api/pair/code")).json()
    assert code["qr"].startswith("blinder://pair?server=http%3A%2F%2F") and code["qr"].endswith(code["code"])
    client.cookies.clear()
    first = await client.post("/api/pair/claim", json={"code": code["code"], "device_name": "A"})
    second = await client.post("/api/pair/claim", json={"code": code["code"], "device_name": "B"})
    assert first.status_code == 200 and second.status_code == 400


async def test_revoked_device_is_locked_out(client: httpx.AsyncClient) -> None:
    headers = await pair(client)
    assert (await client.get("/api/config", headers=headers)).status_code == 200
    await login(client)
    device_id = (await client.get("/api/devices")).json()["items"][0]["id"]
    assert (await client.delete(f"/api/devices/{device_id}")).status_code == 204
    client.cookies.clear()
    assert (await client.get("/api/config", headers=headers)).status_code == 401


async def test_config_and_livekit_token_for_the_phone(client: httpx.AsyncClient) -> None:
    headers = await pair(client)
    config = (await client.get("/api/config", headers=headers)).json()
    assert (
        config["stream"] == "livekit"
        and config["languages"] == ["en", "fr", "ar"]
        and config["tts"] == "elevenlabs"
    )
    token = (await client.post("/api/livekit/token", headers=headers)).json()
    assert (
        token["identity"].startswith("phone-")
        and token["room"] == "blinder"
        and token["token"].count(".") == 2
    )
    assert "api_key" not in json.dumps(config).lower()


async def test_ask_streams_ndjson(client: httpx.AsyncClient, make_frame: Any) -> None:
    headers = await pair(client)
    await make_frame(seconds_ago=1)
    async with client.stream(
        "POST", "/api/ask", headers=headers, json={"question": "What's in front of me?", "language": "en-US"}
    ) as r:
        assert r.status_code == 200 and r.headers["content-type"].startswith("application/x-ndjson")
        events = [json.loads(line) async for line in r.aiter_lines() if line.strip()]
    assert events[0]["type"] == "meta" and events[-1]["type"] == "done"
    assert [e["type"] for e in events].count("text") == 2

    timing = await client.post(
        f"/api/questions/{events[0]['question_id']}/client-timing",
        headers=headers,
        json={"speech_end_to_first_audio_ms": 1830},
    )
    assert timing.status_code == 204
    await login(client)
    history = (await client.get("/api/questions")).json()["items"]
    assert history[0]["client_timing"] == {"speech_end_to_first_audio_ms": 1830.0}
    assert history[0]["frames"][0]["image_url"].startswith("/api/frames/")


async def test_ask_validates_input(client: httpx.AsyncClient) -> None:
    headers = await pair(client)
    assert (await client.post("/api/ask", headers=headers, json={"question": ""})).status_code == 422
    assert (await client.post("/api/ask", headers=headers, json={"question": "x" * 501})).status_code == 422
    assert (await client.post("/api/ask", json={"question": "hi"})).status_code == 401


async def test_frame_upload_and_timeline(client: httpx.AsyncClient) -> None:
    headers = await pair(client)
    for i in range(3):
        jpeg = cv2.imencode(".jpg", scene(i))[1].tobytes()
        r = await client.post(
            "/api/frames",
            headers=headers,
            files={"image": ("f.jpg", jpeg, "image/jpeg")},
            data={"session_id": "s-test", "sharpness": "120"},
        )
        assert r.status_code == 202, r.text
    bad = await client.post(
        "/api/frames",
        headers=headers,
        files={"image": ("f.jpg", b"notajpeg", "image/jpeg")},
        data={"session_id": "s-test"},
    )
    assert bad.status_code == 415

    import asyncio

    await asyncio.sleep(1.4)  # let the picker close its last slot (ticks every 0.25 s)
    await login(client)
    frames = (await client.get("/api/frames")).json()["items"]
    assert len(frames) >= 1
    image = await client.get(frames[0]["image_url"])
    assert image.status_code == 200 and image.headers["content-type"] == "image/jpeg"


async def test_alerts(client: httpx.AsyncClient) -> None:
    headers = await pair(client)
    r = await client.post(
        "/api/alerts", headers=headers, json={"kind": "door", "confidence": 0.8, "box": [0.3, 0.1, 0.6, 0.9]}
    )
    assert r.status_code == 202
    assert (
        await client.post("/api/alerts", headers=headers, json={"kind": "door", "confidence": 2})
    ).status_code == 422
    await login(client)
    assert (await client.get("/api/alerts")).json()["items"][0]["kind"] == "door"


async def test_feedback_requires_consent(client: httpx.AsyncClient) -> None:
    body = {
        "consent": False,
        "language": "en",
        "ratings": {"usefulness": 4, "speed": 3, "clarity": 5, "trust": 4},
    }
    assert (await client.post("/api/feedback", json=body)).status_code == 422
    body["consent"] = True
    assert (await client.post("/api/feedback", json=body)).status_code == 201
    await login(client)
    summary = (await client.get("/api/feedback")).json()["summary"]
    assert summary["count"] == 1 and summary["avg"]["clarity"] == 5


async def test_stt_proxy(client: httpx.AsyncClient) -> None:
    headers = await pair(client)
    r = await client.post(
        "/api/stt",
        headers=headers,
        files={"audio": ("q.m4a", b"\x00" * 100, "audio/mp4")},
        data={"language": "ar"},
    )
    assert r.json() == {"text": "what is in front of me", "language": "ar"}


async def test_security_headers_and_cors(client: httpx.AsyncClient) -> None:
    r = await client.get("/healthz", headers={"Origin": "http://localhost:3000"})
    assert r.headers["x-content-type-options"] == "nosniff"
    assert r.headers["access-control-allow-origin"] == "http://localhost:3000"
    assert r.headers["access-control-allow-credentials"] == "true"
    evil = await client.get("/healthz", headers={"Origin": "http://evil.example"})
    assert "access-control-allow-origin" not in evil.headers
