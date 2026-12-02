"""The HTTP API against docs/API.md: dashboard login, accounts (email + password, Sign in with
Apple, sign out, delete, admin actions), device-only routes, ask stream, frames, alerts,
feedback consent, status. Real database, fake AI services, a test key standing in for Apple's."""

from __future__ import annotations

import asyncio
import json
import uuid
from collections.abc import AsyncIterator
from typing import Any

import cv2
import httpx
import pytest
from sqlalchemy import select

from blinder.api.app import create_app
from blinder.db.models import Frame, User
from tests.conftest import TEST_ACCOUNT, TEST_EMAIL, TEST_PASSWORD, make_apple_token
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
    """The dashboard (admin) logs in."""
    r = await client.post("/api/auth/login", json={"password": "pw-for-tests"})
    assert r.status_code == 200 and "blinder_session" in r.cookies


async def phone(
    client: httpx.AsyncClient, email: str = TEST_EMAIL, password: str = TEST_PASSWORD
) -> dict[str, str]:
    """A phone signs in to an account (the test account by default); returns its auth header."""
    r = await client.post(
        "/api/account/signin", json={"email": email, "password": password, "device_name": "iPhone 15"}
    )
    assert r.status_code == 200, r.text
    return {"Authorization": f"Bearer {r.json()['token']}"}


async def new_account(client: httpx.AsyncClient, email: str) -> tuple[dict[str, str], str]:
    r = await client.post(
        "/api/account/signup",
        json={"email": email, "password": "a-good-password", "name": "Maya", "device_name": "iPhone 15"},
    )
    assert r.status_code == 201, r.text
    return {"Authorization": f"Bearer {r.json()['token']}"}, r.json()["account"]["id"]


# ---------------------------------------------------------------------- basics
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
        "/api/accounts",
        "/api/feedback",
        "/api/alerts",
    ):
        assert (await client.get(path)).status_code == 401, path
    await login(client)
    assert (await client.get("/api/auth/me")).json() == {"role": "admin"}
    assert (await client.get("/api/status")).status_code == 200


async def test_pairing_is_gone(client: httpx.AsyncClient) -> None:
    await login(client)
    assert (await client.post("/api/pair/code")).status_code == 404
    assert (await client.post("/api/pair/claim", json={"code": "123456"})).status_code == 404


# ---------------------------------------------------------------------- accounts: email + password
async def test_sign_up_then_sign_in(client: httpx.AsyncClient) -> None:
    headers, user_id = await new_account(client, "  Maya@Example.com ")
    me = (await client.get("/api/account", headers=headers)).json()
    assert me == {
        "id": user_id,
        "email": "maya@example.com",
        "name": "Maya",
        "sign_in": ["password"],
        "plan": "free",
        "created_at": me["created_at"],
    }
    again = await phone(client, "maya@example.com", "a-good-password")
    assert (await client.get("/api/config", headers=again)).status_code == 200
    assert (await client.get("/api/config", headers=headers)).status_code == 200  # both phones work


async def test_sign_up_rules(client: httpx.AsyncClient) -> None:
    def body(**kw: Any) -> dict[str, Any]:
        return {"email": "new@blinder.local", "password": "long-enough", "device_name": "iPhone"} | kw

    assert (await client.post("/api/account/signup", json=body(email="not-an-email"))).status_code == 422
    assert (await client.post("/api/account/signup", json=body(password="short"))).status_code == 422
    assert (await client.post("/api/account/signup", json=body(device_name="   "))).status_code == 422
    taken = await client.post("/api/account/signup", json=body(email=TEST_EMAIL.upper()))
    assert taken.status_code == 409


async def test_wrong_password_and_unknown_email_look_the_same(client: httpx.AsyncClient) -> None:
    wrong = await client.post(
        "/api/account/signin", json={"email": TEST_EMAIL, "password": "nope-nope", "device_name": "x"}
    )
    unknown = await client.post(
        "/api/account/signin",
        json={"email": "who@blinder.local", "password": "nope-nope", "device_name": "x"},
    )
    assert wrong.status_code == unknown.status_code == 401
    assert wrong.json() == unknown.json() == {"detail": "wrong email or password"}


async def test_sign_in_is_rate_limited_per_email(client: httpx.AsyncClient) -> None:
    body = {"email": TEST_EMAIL, "password": "guess-guess", "device_name": "x"}
    codes = [(await client.post("/api/account/signin", json=body)).status_code for _ in range(6)]
    assert codes[:5] == [401] * 5 and codes[5] == 429


async def test_sign_out_locks_only_that_phone_out(client: httpx.AsyncClient) -> None:
    first, second = await phone(client), await phone(client)
    assert (await client.post("/api/account/signout", headers=first)).status_code == 204
    assert (await client.get("/api/config", headers=first)).status_code == 401
    assert (await client.get("/api/config", headers=second)).status_code == 200


async def test_deleting_my_account_deletes_everything_from_it(
    client: httpx.AsyncClient, services: Any, make_frame: Any
) -> None:
    headers = await phone(client)
    frame_id = await make_frame(seconds_ago=1)
    async with services.db.session() as s:
        key = (await s.execute(select(Frame.image_key).where(Frame.id == frame_id))).scalar_one()
    assert (await client.delete("/api/account", headers=headers)).status_code == 204
    assert (await client.get("/api/account", headers=headers)).status_code == 401
    assert await services.images.get(key) is None and await services.vectors.count() == 0
    async with services.db.session() as s:
        assert (await s.execute(select(Frame.id))).first() is None
    signin = await client.post(
        "/api/account/signin", json={"email": TEST_EMAIL, "password": TEST_PASSWORD, "device_name": "x"}
    )
    assert signin.status_code == 401


# ---------------------------------------------------------------------- accounts: Sign in with Apple
async def test_sign_in_with_apple_creates_then_finds_the_account(
    client: httpx.AsyncClient, apple_key: Any
) -> None:
    async def apple(nonce: str, **kw: Any) -> httpx.Response:
        token = make_apple_token(apple_key, sub="apple-001", raw_nonce=nonce, **kw)
        return await client.post(
            "/api/account/apple",
            json={"identity_token": token, "nonce": nonce, "name": "Rami", "device_name": "iPhone 15"},
        )

    first = await apple("first-nonce-0123456789", email="rami@privaterelay.appleid.com")
    assert first.status_code == 200, first.text
    assert first.json()["created"] is True and first.json()["account"]["sign_in"] == ["apple"]
    assert first.json()["account"]["email"] == "rami@privaterelay.appleid.com"
    later = await apple("second-nonce-0123456789")  # Apple sends no email on later sign-ins
    assert later.json()["created"] is False and later.json()["account"]["id"] == first.json()["account"]["id"]
    headers = {"Authorization": f"Bearer {later.json()['token']}"}
    assert (await client.get("/api/account", headers=headers)).json()["name"] == "Rami"


async def _apple_sign_in(
    client: httpx.AsyncClient, apple_key: Any, sub: str, email: str | None
) -> httpx.Response:
    nonce = f"nonce-{sub}-0123456789"
    token = make_apple_token(apple_key, sub=sub, raw_nonce=nonce, email=email)
    return await client.post(
        "/api/account/apple", json={"identity_token": token, "nonce": nonce, "device_name": "iPhone"}
    )


async def test_apple_never_links_to_an_existing_email_account(
    client: httpx.AsyncClient, apple_key: Any, services: Any
) -> None:
    r = await _apple_sign_in(client, apple_key, "apple-002", TEST_EMAIL)
    assert r.status_code == 409 and "token" not in r.json()
    assert "sign in with your email and password" in r.json()["detail"].lower()
    async with services.db.session() as s:
        account = await s.get(User, TEST_ACCOUNT)
        assert account is not None and account.apple_sub is None  # nothing was linked
        assert (await s.execute(select(User.id).where(User.apple_sub == "apple-002"))).first() is None
    # The email and password still work.
    assert (await phone(client))["Authorization"].startswith("Bearer ")


async def test_a_pre_registered_email_cannot_capture_an_apple_sign_in(
    client: httpx.AsyncClient, apple_key: Any
) -> None:
    """Nobody proves they own an email when signing up, so someone could register a victim's
    email (here on the family website) and wait for the victim's Sign in with Apple."""
    register = {"name": "Mallory", "email": "mallory@example.com", "password": "attacker-pass-1"}
    assert (await client.post("/api/family/register", json=register)).status_code == 201
    victim = {"name": "Victim", "email": "victim@icloud.com", "password": "attacker-pass-2"}
    added = await client.post("/api/family/people", json=victim)
    assert added.status_code == 201
    client.cookies.clear()

    r = await _apple_sign_in(client, apple_key, "victim-apple-id", "victim@icloud.com")
    assert r.status_code == 409 and "token" not in r.json()

    # The attacker's password still opens only the account they made, which never received the
    # victim's Apple sign-in, so nothing the victim's phone films can reach it.
    attacker = await client.post(
        "/api/account/signin",
        json={"email": "victim@icloud.com", "password": "attacker-pass-2", "device_name": "x"},
    )
    me = await client.get("/api/account", headers={"Authorization": f"Bearer {attacker.json()['token']}"})
    assert me.json()["sign_in"] == ["password"]


async def test_apple_email_held_by_another_apple_id_makes_a_separate_account(
    client: httpx.AsyncClient, apple_key: Any
) -> None:
    first = await _apple_sign_in(client, apple_key, "apple-a", "shared@example.com")
    assert first.status_code == 200 and first.json()["created"] is True
    second = await _apple_sign_in(client, apple_key, "apple-b", "shared@example.com")
    assert second.status_code == 200 and second.json()["created"] is True
    assert second.json()["account"]["id"] != first.json()["account"]["id"]
    assert second.json()["account"]["email"] is None


async def test_apple_tokens_are_checked(client: httpx.AsyncClient, apple_key: Any, services: Any) -> None:
    nonce = "the-real-nonce-0123456789"

    async def status_for(token: str, sent_nonce: str = nonce) -> int:
        body = {"identity_token": token, "nonce": sent_nonce, "device_name": "iPhone"}
        return (await client.post("/api/account/apple", json=body)).status_code

    assert (
        await status_for(make_apple_token(apple_key, sub="a", raw_nonce=nonce), "another-nonce-012345") == 401
    )
    assert (
        await status_for(make_apple_token(apple_key, sub="a", raw_nonce=nonce, audience="com.someone.else"))
        == 401
    )
    assert (
        await status_for(make_apple_token(apple_key, sub="a", raw_nonce=nonce, issuer="https://evil")) == 401
    )
    assert await status_for(make_apple_token(apple_key, sub="a", raw_nonce=nonce, expires_in=-120)) == 401
    from cryptography.hazmat.primitives.asymmetric import rsa

    forger = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    assert await status_for(make_apple_token(forger, sub="a", raw_nonce=nonce)) == 401

    from blinder.accounts.apple import AppleVerifier

    services.apple = AppleVerifier([])  # no APPLE_AUDIENCE on this server
    assert await status_for(make_apple_token(apple_key, sub="a", raw_nonce=nonce)) == 503


# ---------------------------------------------------------------------- accounts: the dashboard
async def test_admin_lists_disables_resets_and_deletes(client: httpx.AsyncClient, make_frame: Any) -> None:
    headers = await phone(client)
    await make_frame(seconds_ago=1)
    await login(client)
    row = (await client.get("/api/accounts")).json()["items"][0]
    assert row["id"] == str(TEST_ACCOUNT) and row["devices"] == 1 and row["frames"] == 1
    assert row["disabled"] is False and row["last_seen_at"] is not None

    disabled = await client.patch(f"/api/accounts/{TEST_ACCOUNT}", json={"disabled": True})
    assert disabled.json()["disabled"] is True and disabled.json()["devices"] == 0
    client.cookies.clear()
    assert (await client.get("/api/config", headers=headers)).status_code == 401  # signed out
    blocked = await client.post(
        "/api/account/signin", json={"email": TEST_EMAIL, "password": TEST_PASSWORD, "device_name": "x"}
    )
    assert blocked.status_code == 403 and blocked.json() == {"detail": "account disabled"}

    await login(client)
    await client.patch(f"/api/accounts/{TEST_ACCOUNT}", json={"disabled": False})
    reset = await client.post(f"/api/accounts/{TEST_ACCOUNT}/password", json={"password": "brand-new-pass"})
    assert reset.status_code == 204
    client.cookies.clear()
    assert (
        await client.post(
            "/api/account/signin", json={"email": TEST_EMAIL, "password": TEST_PASSWORD, "device_name": "x"}
        )
    ).status_code == 401
    headers = await phone(client, TEST_EMAIL, "brand-new-pass")

    await login(client)
    assert (await client.post(f"/api/accounts/{TEST_ACCOUNT}/signout")).status_code == 204
    assert (await client.delete(f"/api/accounts/{TEST_ACCOUNT}")).status_code == 204
    assert (await client.get("/api/accounts")).json()["items"] == []
    assert (await client.delete(f"/api/accounts/{TEST_ACCOUNT}")).status_code == 404
    client.cookies.clear()
    assert (await client.get("/api/config", headers=headers)).status_code == 401


async def test_a_disabled_account_gets_403_on_every_phone_route(
    client: httpx.AsyncClient, services: Any
) -> None:
    headers = await phone(client)
    from datetime import UTC, datetime

    from sqlalchemy import update

    from blinder.db.models import User

    async with services.db.session() as s:  # disabled without signing out (e.g. by a payment check later)
        await s.execute(update(User).where(User.id == TEST_ACCOUNT).values(disabled_at=datetime.now(UTC)))
    r = await client.get("/api/config", headers=headers)
    assert r.status_code == 403 and r.json() == {"detail": "account disabled"}


# ---------------------------------------------------------------------- the phone's other routes
async def test_config_and_livekit_token_for_the_phone(client: httpx.AsyncClient) -> None:
    headers = await phone(client)
    config = (await client.get("/api/config", headers=headers)).json()
    assert (
        config["stream"] == "livekit"
        and config["languages"] == ["en", "fr", "ar"]
        and config["tts"] == "elevenlabs"
    )
    token = (await client.post("/api/livekit/token", headers=headers)).json()
    assert (
        token["identity"].startswith("phone-")
        and token["room"] == f"person-{TEST_ACCOUNT}"  # its own account's room, never a shared one
        and token["token"].count(".") == 2
    )
    assert config["room"] == token["room"]
    assert "api_key" not in json.dumps(config).lower()


async def test_ask_streams_ndjson(client: httpx.AsyncClient, make_frame: Any) -> None:
    headers = await phone(client)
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
    history = (await client.get("/api/questions", params={"user_id": str(TEST_ACCOUNT)})).json()["items"]
    assert history[0]["client_timing"] == {"speech_end_to_first_audio_ms": 1830.0}
    assert history[0]["user_id"] == str(TEST_ACCOUNT)
    assert history[0]["frames"][0]["image_url"].startswith("/api/frames/")
    assert (await client.get("/api/questions", params={"user_id": str(uuid.uuid4())})).json()["items"] == []


async def test_dashboard_asks_about_one_account(client: httpx.AsyncClient, make_frame: Any) -> None:
    await make_frame(seconds_ago=1)
    await login(client)
    assert (
        await client.post("/api/ask", json={"question": "What's here?", "audio": False})
    ).status_code == 422
    missing = await client.post("/api/ask", json={"question": "hi", "user_id": str(uuid.uuid4())})
    assert missing.status_code == 404
    async with client.stream(
        "POST",
        "/api/ask",
        json={"question": "What's in front of me?", "audio": False, "user_id": str(TEST_ACCOUNT)},
    ) as r:
        events = [json.loads(line) async for line in r.aiter_lines() if line.strip()]
    assert len(events[0]["frame_ids"]) == 1


async def test_a_phone_never_hears_about_another_accounts_camera(
    client: httpx.AsyncClient, make_frame: Any
) -> None:
    await make_frame(seconds_ago=1, ocr_text="EXIT", ocr_confidence=0.95)  # the test account's camera
    stranger, _ = await new_account(client, "stranger@blinder.local")
    async with client.stream(
        "POST",
        "/api/ask",
        headers=stranger,
        json={"question": "What's in front of me?", "audio": False, "user_id": str(TEST_ACCOUNT)},
    ) as r:
        events = [json.loads(line) async for line in r.aiter_lines() if line.strip()]
    assert events[0]["frame_ids"] == [] and events[0]["said_not_sure"] is True


async def test_ask_validates_input(client: httpx.AsyncClient) -> None:
    headers = await phone(client)
    assert (await client.post("/api/ask", headers=headers, json={"question": ""})).status_code == 422
    assert (await client.post("/api/ask", headers=headers, json={"question": "x" * 501})).status_code == 422
    assert (await client.post("/api/ask", json={"question": "hi"})).status_code == 401


async def test_frame_upload_and_timeline(client: httpx.AsyncClient) -> None:
    headers = await phone(client)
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

    await asyncio.sleep(1.4)  # let the picker close its last slot (ticks every 0.25 s)
    await login(client)
    frames = (await client.get("/api/frames", params={"user_id": str(TEST_ACCOUNT)})).json()["items"]
    assert len(frames) >= 1 and frames[0]["user_id"] == str(TEST_ACCOUNT)
    image = await client.get(frames[0]["image_url"])
    assert image.status_code == 200 and image.headers["content-type"] == "image/jpeg"
    assert (await client.get("/api/frames", params={"user_id": str(uuid.uuid4())})).json()["items"] == []
    phones = (await client.get("/api/status")).json()["phones"]
    assert [p["user_id"] for p in phones] == [str(TEST_ACCOUNT)]


async def test_a_frame_claiming_a_huge_size_is_refused_before_decoding(client: httpx.AsyncClient) -> None:
    """A few hundred bytes of JPEG can claim 30000 x 30000 pixels: decoding it in full takes
    2.7 GB and blocks the API's event loop. The phone sends camera frames (1080p at most)."""
    import struct

    from tests.conftest import _tiny_jpeg

    headers = await phone(client)
    data = bytearray(_tiny_jpeg())
    sof = data.index(b"\xff\xc0")  # baseline frame header: length, precision, height, width
    struct.pack_into(">HH", data, sof + 5, 12000, 12000)
    r = await client.post(
        "/api/frames",
        headers=headers,
        files={"image": ("f.jpg", bytes(data), "image/jpeg")},
        data={"session_id": "s-test"},
    )
    assert r.status_code == 413, r.text


async def test_alerts(client: httpx.AsyncClient) -> None:
    headers = await phone(client)
    r = await client.post(
        "/api/alerts", headers=headers, json={"kind": "door", "confidence": 0.8, "box": [0.3, 0.1, 0.6, 0.9]}
    )
    assert r.status_code == 202
    assert (
        await client.post("/api/alerts", headers=headers, json={"kind": "door", "confidence": 2})
    ).status_code == 422
    await login(client)
    alert = (await client.get("/api/alerts")).json()["items"][0]
    assert alert["kind"] == "door" and alert["user_id"] == str(TEST_ACCOUNT)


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
    headers = await phone(client)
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
    preflight = await client.options(
        f"/api/accounts/{TEST_ACCOUNT}",
        headers={"Origin": "http://localhost:3000", "Access-Control-Request-Method": "PATCH"},
    )
    assert "PATCH" in preflight.headers["access-control-allow-methods"]
