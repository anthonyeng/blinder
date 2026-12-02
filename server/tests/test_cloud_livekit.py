"""Cloud mode with LiveKit Cloud (`"stream": "livekit+http"`, docs/API.md /api/config).

On Render's free plan the API cannot decode video, so the phone publishes its live video to
LiveKit Cloud (for the website) AND uploads its kept frames over HTTP (for memory and answers).
The API only signs tokens with the LiveKit Cloud key: no server-side reader, no HLS output.

Unit tests: which `stream` each mode gives, and that a token signed with the cloud credentials
carries the right room, grants, identity and expiry (and is accepted by LiveKit's own verifier).
Integration tests (PostgreSQL): /api/config, the three token routes, family isolation, HLS
off, and /readyz without any LiveKit running.
"""

from __future__ import annotations

import time
import uuid
from collections.abc import AsyncIterator
from datetime import timedelta
from pathlib import Path
from typing import Any

import httpx
import jwt
import pytest
from pydantic import SecretStr

from blinder.api.app import create_app
from blinder.api.routes.streaming import PHONE_TOKEN_TTL, livekit_token
from blinder.config import Settings
from tests.conftest import APPLE_AUDIENCE, TEST_ACCOUNT, _test_url
from tests.test_live_rooms import (
    A_FAMILY,
    A_PERSON,
    B_FAMILY,
    B_PERSON,
    _family_with_person,
    _login_family,
    _phone,
)

CLOUD_URL = "wss://blinder-demo.livekit.cloud"
CLOUD_KEY = "APIcloudtestkey"
CLOUD_SECRET = "cloud-secret-for-tests-" + "x" * 24


def _settings(tmp_path: Path, **kw: Any) -> Settings:
    base: dict[str, Any] = {
        "mode": "cloud",
        "database_url": _test_url(),
        "data_dir": tmp_path,
        "anthropic_api_key": SecretStr("test-key"),
        "dashboard_password": SecretStr("pw-for-tests"),
        "session_secret": SecretStr("s" * 64),
        # Render's blueprint generates a random LIVEKIT_API_SECRET: never the public default.
        "livekit_api_secret": SecretStr("g" * 40),
        "apple_audience": APPLE_AUDIENCE,
        "retention_seconds": 600,
        "confidence_threshold": 0.45,
        "otel_exporter_otlp_endpoint": None,
    }
    return Settings(_env_file=None, **(base | kw))  # type: ignore[call-arg]


def _cloud_livekit(tmp_path: Path, **kw: Any) -> Settings:
    return _settings(
        tmp_path,
        livekit_url=CLOUD_URL,
        livekit_api_key=CLOUD_KEY,
        livekit_api_secret=SecretStr(CLOUD_SECRET),
        **kw,
    )


def _claims(token: str, secret: str = CLOUD_SECRET) -> dict[str, Any]:
    return dict(jwt.decode(token, secret, algorithms=["HS256"]))


# ---------------------------------------------------------------- stream modes (unit)
def test_each_mode_tells_the_phone_its_stream(tmp_path: Path) -> None:
    full = Settings(_env_file=None, mode="full")  # type: ignore[call-arg]
    lite = Settings(_env_file=None, mode="lite")  # type: ignore[call-arg]
    assert (full.stream_mode, full.live_video, full.hls_available) == ("livekit", True, True)
    assert (lite.stream_mode, lite.live_video, lite.hls_available) == ("http", False, False)

    # Render as it was: no LIVEKIT_URL (the local default) and a generated secret -> "http".
    plain = _settings(tmp_path)
    assert not plain.livekit_cloud and plain.stream_mode == "http" and not plain.live_video
    # LiveKit Cloud configured -> video AND frames, the cloud URL for the phone and the browser.
    cloud = _cloud_livekit(tmp_path)
    assert cloud.livekit_cloud and cloud.stream_mode == "livekit+http"
    assert cloud.live_video and not cloud.hls_available
    assert cloud.livekit_url_for_clients == CLOUD_URL
    assert cloud.models_off and cloud.is_lite  # still cloud mode: no models, frames over HTTP

    # Half a configuration is no configuration (the phone would get tokens LiveKit refuses).
    assert _settings(tmp_path, livekit_url=CLOUD_URL).stream_mode == "http"  # key left "blinder"
    assert _settings(tmp_path, livekit_url="", livekit_api_key=CLOUD_KEY).stream_mode == "http"
    no_secret = _settings(
        tmp_path, livekit_url=CLOUD_URL, livekit_api_key=CLOUD_KEY, livekit_api_secret=SecretStr(" ")
    )
    assert no_secret.stream_mode == "http"
    assert (
        _settings(tmp_path, livekit_url="https://x.livekit.cloud", livekit_api_key=CLOUD_KEY).stream_mode
        == "http"
    )
    # LIVEKIT_PUBLIC_URL still wins for clients when given.
    assert _cloud_livekit(tmp_path, livekit_public_url="wss://other.example").livekit_url_for_clients == (
        "wss://other.example"
    )
    # Full and lite mode ignore a LiveKit Cloud URL for the stream choice.
    lite_cloud = Settings(  # type: ignore[call-arg]
        _env_file=None, mode="lite", livekit_url=CLOUD_URL, livekit_api_key=CLOUD_KEY
    )
    assert lite_cloud.stream_mode == "http" and not lite_cloud.livekit_cloud


def test_tokens_are_signed_with_the_cloud_key(tmp_path: Path) -> None:
    s = _cloud_livekit(tmp_path)
    room = f"person-{TEST_ACCOUNT}"
    before = int(time.time())
    phone = livekit_token(s, "phone-abc", room, publish=True, ttl=PHONE_TOKEN_TTL)
    assert phone["url"] == CLOUD_URL and phone["room"] == room and phone["identity"] == "phone-abc"
    assert phone["hls"] is False
    c = _claims(phone["token"])
    assert c["iss"] == CLOUD_KEY and c["sub"] == "phone-abc" and c["name"] == "phone-abc"
    assert before - 1 <= c["nbf"] <= int(time.time()) and c["exp"] - c["nbf"] == 6 * 3600
    assert c["video"] == {
        "roomJoin": True,
        "room": room,
        "canPublish": True,
        "canSubscribe": False,
        "canPublishData": True,
        "canUpdateOwnMetadata": False,
        "hidden": False,
    }
    # Not signed with the local secret, or any other.
    with pytest.raises(jwt.InvalidSignatureError):
        jwt.decode(phone["token"], "g" * 40, algorithms=["HS256"])

    viewer = livekit_token(s, "family-1", room, publish=False, hidden=True, ttl=timedelta(minutes=15))
    v = _claims(viewer["token"])["video"]
    assert v["canSubscribe"] and v["hidden"] and not v["canPublish"] and not v["canPublishData"]
    assert not any(v.get(k) for k in ("roomAdmin", "roomCreate", "roomList", "roomRecord", "ingressAdmin"))
    assert _claims(viewer["token"])["exp"] - _claims(viewer["token"])["nbf"] == 15 * 60


def test_livekits_own_verifier_accepts_the_token(tmp_path: Path) -> None:
    """The token is made with PyJWT (no LiveKit SDK import in the API); LiveKit's verifier reads it
    exactly as one from its own AccessToken."""
    api = pytest.importorskip("livekit.api")
    s = _cloud_livekit(tmp_path)
    token = livekit_token(s, "dashboard-1", "person-x", publish=False)["token"]
    claims = api.TokenVerifier(CLOUD_KEY, CLOUD_SECRET).verify(token)
    assert claims.identity == "dashboard-1" and claims.name == "dashboard-1"
    assert claims.video.room == "person-x" and claims.video.room_join
    assert claims.video.can_subscribe and not claims.video.can_publish and not claims.video.can_publish_data
    with pytest.raises(Exception):  # noqa: B017 - any refusal will do
        api.TokenVerifier(CLOUD_KEY, "another-secret-" + "y" * 30).verify(token)


# ---------------------------------------------------------------- the API (integration)
@pytest.fixture
def settings(tmp_path: Path, request: pytest.FixtureRequest) -> Settings:
    """Overrides conftest's: cloud mode, with LiveKit Cloud unless the test says `plain`."""
    param = getattr(request, "param", "livekit")
    if param == "plain":
        return _settings(tmp_path, storage_backend="local", qdrant_url=None)
    if param == "voice":  # + ELEVENLABS_API_KEY (the services use conftest's FakeTTS, never the API)
        return _cloud_livekit(
            tmp_path, storage_backend="local", qdrant_url=None, elevenlabs_api_key=SecretStr("el-test")
        )
    return _cloud_livekit(tmp_path, storage_backend="local", qdrant_url=None)


@pytest.fixture
async def client(services: Any) -> AsyncIterator[httpx.AsyncClient]:
    app = create_app(services.settings, services=services)
    async with app.router.lifespan_context(app):
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as c:
            yield c


@pytest.mark.integration
async def test_cloud_with_livekit_tells_the_phone_livekit_and_http(client: httpx.AsyncClient) -> None:
    person_a = await _family_with_person(client, A_FAMILY, A_PERSON)
    phone_a = await _phone(client, A_PERSON)
    cfg = (await client.get("/api/config", headers=phone_a)).json()
    assert cfg["mode"] == "cloud" and cfg["stream"] == "livekit+http"
    assert cfg["livekit_url"] == CLOUD_URL and cfg["room"] == f"person-{person_a}"
    assert cfg["tts"] == "device"

    # The phone: its own room on LiveKit Cloud, publish only.
    r = await client.post("/api/livekit/token", headers=phone_a)
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["url"] == CLOUD_URL and body["room"] == f"person-{person_a}" and body["hls"] is False
    c = _claims(body["token"])
    assert c["iss"] == CLOUD_KEY and c["sub"] == body["identity"] and c["sub"].startswith("phone-")
    assert c["video"]["room"] == f"person-{person_a}"
    assert c["video"]["canPublish"] and c["video"]["canPublishData"] and not c["video"]["canSubscribe"]
    assert c["exp"] - c["nbf"] == 6 * 3600

    # ... and its kept frames still go to POST /api/frames (the HTTP half of "livekit+http").
    from tests.conftest import _tiny_jpeg

    r = await client.post(
        "/api/frames",
        headers=phone_a,
        files={"image": ("f.jpg", _tiny_jpeg(), "image/jpeg")},
        data={"captured_at": "2026-12-02T12:00:00Z", "session_id": "s-cloud"},
    )
    assert r.status_code == 202, r.text


@pytest.mark.integration
async def test_cloud_tokens_keep_every_room_apart(client: httpx.AsyncClient) -> None:
    person_a = await _family_with_person(client, A_FAMILY, A_PERSON)
    person_b = await _family_with_person(client, B_FAMILY, B_PERSON)

    # The family member of A: A's room on LiveKit Cloud only, subscribe only, hidden, 15 min.
    await _login_family(client, A_FAMILY)
    r = await client.post(f"/api/family/people/{person_a}/live-token")
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["url"] == CLOUD_URL and body["hls"] is False
    c = _claims(body["token"])
    assert c["iss"] == CLOUD_KEY and c["sub"] == body["identity"] and c["sub"].startswith("family-")
    assert c["video"]["room"] == body["room"] == f"person-{person_a}"
    assert c["video"]["canSubscribe"] and c["video"]["hidden"]
    assert not c["video"]["canPublish"] and not c["video"]["canPublishData"]
    assert c["exp"] - c["nbf"] <= 15 * 60
    # No token for B's room (the same 404 as for nobody), and no HLS in cloud mode.
    assert (await client.post(f"/api/family/people/{person_b}/live-token")).status_code == 404
    assert (await client.post(f"/api/family/people/{uuid.uuid4()}/live-token")).status_code == 404
    assert (await client.get(f"/api/family/people/{person_a}/hls/index.m3u8")).status_code == 404
    # B's family member: B's room only.
    await _login_family(client, B_FAMILY)
    r = await client.post(f"/api/family/people/{person_b}/live-token")
    assert _claims(r.json()["token"])["video"]["room"] == f"person-{person_b}"
    assert (await client.post(f"/api/family/people/{person_a}/live-token")).status_code == 404

    # The team: one account's room per token, subscribe only, on LiveKit Cloud.
    client.cookies.clear()
    assert (await client.post("/api/auth/login", json={"password": "pw-for-tests"})).status_code == 200
    assert (await client.post("/api/livekit/token")).status_code == 422
    r = await client.post("/api/livekit/token", json={"user_id": person_b})
    body = r.json()
    c = _claims(body["token"])
    assert body["url"] == CLOUD_URL and body["hls"] is False
    assert c["video"]["room"] == f"person-{person_b}" and c["sub"].startswith("dashboard-")
    assert c["video"]["canSubscribe"] and not c["video"]["canPublish"] and not c["video"]["canPublishData"]
    assert (await client.get(f"/api/live/hls/{person_b}/index.m3u8")).status_code == 404
    cfg = (await client.get("/api/config")).json()
    assert cfg["stream"] == "livekit+http" and cfg["room"] is None

    # /readyz never depends on LiveKit (none runs here).
    r = await client.get("/readyz")
    assert r.status_code == 200 and "livekit" not in r.json()["checks"]


@pytest.mark.integration
@pytest.mark.parametrize("settings", ["plain"], indirect=True)
async def test_cloud_without_livekit_stays_http_only(client: httpx.AsyncClient) -> None:
    person_a = await _family_with_person(client, A_FAMILY, A_PERSON)
    phone_a = await _phone(client, A_PERSON)
    cfg = (await client.get("/api/config", headers=phone_a)).json()
    assert cfg["mode"] == "cloud" and cfg["stream"] == "http"
    # No LiveKit to join: no token is signed with the (generated) local secret.
    assert (await client.post("/api/livekit/token", headers=phone_a)).status_code == 409
    await _login_family(client, A_FAMILY)
    assert (await client.post(f"/api/family/people/{person_a}/live-token")).status_code == 409
    client.cookies.clear()
    assert (await client.post("/api/auth/login", json={"password": "pw-for-tests"})).status_code == 200
    assert (await client.post("/api/livekit/token", json={"user_id": person_a})).status_code == 409
    assert (await client.get("/readyz")).status_code == 200


@pytest.mark.integration
@pytest.mark.parametrize("settings", ["voice"], indirect=True)
async def test_cloud_with_an_elevenlabs_key_says_the_server_speaks(client: httpx.AsyncClient) -> None:
    await _family_with_person(client, A_FAMILY, A_PERSON)
    phone_a = await _phone(client, A_PERSON)
    cfg = (await client.get("/api/config", headers=phone_a)).json()
    assert cfg["mode"] == "cloud" and cfg["tts"] == "elevenlabs" and cfg["stream"] == "livekit+http"
    r = await client.get("/api/tts/phrase?key=ready&language=fr", headers=phone_a)
    assert r.status_code == 200 and r.headers["content-type"] == "audio/wav"
