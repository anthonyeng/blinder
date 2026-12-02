"""One LiveKit room per person (blinder/ingest/rooms.py, docs/STREAMING.md "One room per person"):
who gets a token for which room, and what each token may do; the family's live token, HLS replay
and WebSocket events limited to the person they look after; the readers (ingest, verifier, HLS
bridge) following the rooms; and phones only ever recorded in their own account's room.

The end-to-end isolation against a real LiveKit server is in test_live_rooms_sfu.py."""

from __future__ import annotations

import asyncio
import uuid
from collections.abc import AsyncIterator
from datetime import UTC, datetime, timedelta
from typing import Any

import httpx
import jwt
import pytest
from sqlalchemy import update

from blinder.api.app import create_app
from blinder.api.events import EventHub, event_account
from blinder.db.models import Subscription, User
from blinder.ingest.rooms import (
    PhonePresence,
    RoomFollower,
    person_room,
    phone_account,
    room_account,
)
from tests.conftest import TEST_ACCOUNT

A_FAMILY = {"name": "Nadia Haddad", "email": "nadia@example.com", "password": "family-pass-1"}
A_PERSON = {"name": "Georges Haddad", "email": "georges@example.com", "password": "person-pass-1"}
B_FAMILY = {"name": "Rima Khoury", "email": "rima@example.com", "password": "family-pass-2"}
B_PERSON = {"name": "Elias Khoury", "email": "elias@example.com", "password": "person-pass-2"}


# ---------------------------------------------------------------------- room names (unit)
def test_each_account_has_its_own_room() -> None:
    a, b = uuid.uuid4(), uuid.uuid4()
    assert person_room(a) != person_room(b)
    assert room_account(person_room(a)) == a
    for other in ("blinder", "person-", "person-not-a-uuid", f"phone-{a}", f"x-person-{a}"):
        assert room_account(other) is None


def test_phone_presence_counts_only_phones() -> None:
    presence = PhonePresence()
    presence.joined("dashboard-1")
    presence.joined("family-2")
    assert presence.gone_for() >= 0 and presence.seen == set()
    presence.joined("phone-1")
    assert presence.gone_for() == 0.0
    presence.left("phone-1")
    assert presence.gone_for() >= 0.0 and presence.seen == {"phone-1"}


async def test_the_follower_joins_person_rooms_with_a_phone_publishing(settings: Any) -> None:
    started: list[str] = []
    release = asyncio.Event()

    async def session(room: str) -> None:
        started.append(room)
        await release.wait()

    follower = RoomFollower(settings, session, "test")
    a, b, c = (person_room(uuid.uuid4()) for _ in range(3))
    follower.sync({a, b, c}, {a, c, "blinder"})
    await asyncio.sleep(0)
    assert sorted(started) == sorted([a, c])  # b: no phone publishing yet; "blinder": not a person room
    follower.sync({a, b, c}, {a, c})
    await asyncio.sleep(0)
    assert len(started) == 2  # one session per room, not one per poll

    follower.sync({a}, {a})  # LiveKit closed c's room: its session is cancelled
    await asyncio.sleep(0)
    assert set(follower.tasks) == {a}
    release.set()
    await asyncio.sleep(0)
    follower.sync({a}, {a})  # a's session ended while its phone still publishes: again
    await asyncio.sleep(0)
    assert started.count(a) == 2
    for task in follower.tasks.values():
        task.cancel()


# ---------------------------------------------------------------------- events (unit)
def _events(a: uuid.UUID) -> list[dict[str, Any]]:
    return [
        {"type": "scene", "scene": {"user_id": str(a), "summary": "A door ahead."}},
        {"type": "danger_alert", "alert": {"event": "created", "person_user_id": str(a), "kind": "sos"}},
        {"type": "frame.kept", "frame": {"id": "f", "user_id": str(a)}},
        {"type": "question", "question": {"id": "q", "user_id": str(a)}},
        {"type": "alert", "alert": {"id": "d", "user_id": str(a), "kind": "door"}},
    ]


def _drain(queue: asyncio.Queue[dict[str, Any]]) -> list[dict[str, Any]]:
    out = []
    while not queue.empty():
        out.append(queue.get_nowait())
    return out


def test_a_family_socket_only_hears_about_its_own_people() -> None:
    a, b = uuid.uuid4(), uuid.uuid4()
    hub = EventHub()
    team = hub.subscribe()
    family_a = hub.subscribe(frozenset({a}))
    family_b = hub.subscribe(frozenset({b}))
    for event in [*_events(a), *_events(b), {"type": "status", "phones": []}]:
        hub.broadcast(event)
    hub.broadcast({"type": "frames.deleted", "ids": ["f"], "count": 1})

    assert len(_drain(team)) == 12  # the team dashboard: everything
    got_a = _drain(family_a)
    assert [e["type"] for e in got_a] == ["scene", "danger_alert"]
    assert all(event_account(e) == a for e in got_a)
    got_b = _drain(family_b)
    assert [e["type"] for e in got_b] == ["scene", "danger_alert"]
    assert all(event_account(e) == b for e in got_b)

    # An event whose account cannot be told never reaches a family member.
    hub.broadcast({"type": "scene", "scene": {"summary": "no account"}})
    hub.broadcast({"type": "scene", "scene": {"user_id": "not-a-uuid"}})
    assert _drain(family_a) == [] and len(_drain(team)) == 2


def test_a_family_member_can_only_watch_their_own_people() -> None:
    a, b = uuid.uuid4(), uuid.uuid4()
    hub = EventHub()
    family_a = hub.subscribe(frozenset({a}))
    team = hub.subscribe()
    assert not hub.watch(family_a, b) and hub.watched_accounts() == set()
    assert hub.watch(family_a, a) and hub.watched_accounts() == {a}
    assert hub.watch(team, b) and hub.watched_accounts() == {a, b}
    hub.rescope(family_a, frozenset())  # the link is gone: no more watching, no more events
    assert hub.watched_accounts() == {b}
    hub.broadcast(_events(a)[0])
    assert _drain(family_a) == []
    assert hub.has_team_clients
    hub.unsubscribe(team)
    assert not hub.has_team_clients and hub.has_clients


# ---------------------------------------------------------------------- the API (integration)
@pytest.fixture
async def client(services: Any) -> AsyncIterator[httpx.AsyncClient]:
    app = create_app(services.settings, services=services)
    async with app.router.lifespan_context(app):
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as c:
            yield c


def grants(services: Any, token: str) -> dict[str, Any]:
    claims = jwt.decode(token, services.settings.livekit_api_secret.get_secret_value(), algorithms=["HS256"])
    return dict(claims["video"]) | {"identity": claims["sub"], "ttl": claims["exp"] - claims["nbf"]}


async def _family_with_person(
    client: httpx.AsyncClient, family: dict[str, str], person: dict[str, str]
) -> str:
    """Register a family member (the client keeps their cookie) and add their person."""
    client.cookies.clear()
    assert (await client.post("/api/family/register", json=family)).status_code == 201
    r = await client.post("/api/family/people", json={**person, "relationship": "parent"})
    assert r.status_code == 201, r.text
    return str(r.json()["id"])


async def _phone(client: httpx.AsyncClient, person: dict[str, str]) -> dict[str, str]:
    r = await client.post(
        "/api/account/signin",
        json={"email": person["email"], "password": person["password"], "device_name": "iPhone"},
    )
    assert r.status_code == 200, r.text
    return {"Authorization": f"Bearer {r.json()['token']}"}


async def _login_family(client: httpx.AsyncClient, family: dict[str, str]) -> None:
    client.cookies.clear()
    r = await client.post(
        "/api/family/login", json={"email": family["email"], "password": family["password"]}
    )
    assert r.status_code == 200, r.text


@pytest.mark.integration
async def test_tokens_name_one_room_and_what_it_may_do(client: httpx.AsyncClient, services: Any) -> None:
    person_a = await _family_with_person(client, A_FAMILY, A_PERSON)
    person_b = await _family_with_person(client, B_FAMILY, B_PERSON)

    # The phone: its own account's room, publish only.
    phone_a = await _phone(client, A_PERSON)
    g = grants(services, (await client.post("/api/livekit/token", headers=phone_a)).json()["token"])
    assert g["room"] == f"person-{person_a}" and g["identity"].startswith("phone-")
    assert g["canPublish"] and g["canPublishData"] and not g["canSubscribe"]

    # The family member of A: A's room only, subscribe only, hidden, short-lived.
    await _login_family(client, A_FAMILY)
    r = await client.post(f"/api/family/people/{person_a}/live-token")
    assert r.status_code == 200, r.text
    body = r.json()
    g = grants(services, body["token"])
    assert body["room"] == g["room"] == f"person-{person_a}"
    assert g["identity"] == body["identity"] and g["identity"].startswith("family-")
    assert g["canSubscribe"] and g["hidden"]
    assert not g["canPublish"] and not g["canPublishData"] and not g.get("canUpdateOwnMetadata")
    assert not g.get("roomAdmin") and not g.get("roomList") and not g.get("roomCreate")
    assert g["ttl"] <= 15 * 60
    # ... and no token at all for B's room: the same 404 as for a person that does not exist.
    assert (await client.post(f"/api/family/people/{person_b}/live-token")).status_code == 404
    assert (await client.post(f"/api/family/people/{uuid.uuid4()}/live-token")).status_code == 404

    # The team dashboard: one account's room per token, subscribe only.
    client.cookies.clear()
    assert (await client.post("/api/auth/login", json={"password": "pw-for-tests"})).status_code == 200
    assert (await client.post("/api/livekit/token")).status_code == 422  # which account?
    assert (await client.post("/api/livekit/token", json={"user_id": str(uuid.uuid4())})).status_code == 404
    r = await client.post("/api/livekit/token", json={"user_id": person_b})
    g = grants(services, r.json()["token"])
    assert g["room"] == f"person-{person_b}" and g["identity"].startswith("dashboard-")
    assert g["canSubscribe"] and not g["canPublish"] and not g["canPublishData"]
    r = await client.post(f"/api/livekit/token?user_id={TEST_ACCOUNT}")
    assert grants(services, r.json()["token"])["room"] == f"person-{TEST_ACCOUNT}"


@pytest.mark.integration
async def test_family_and_team_sessions_do_not_open_each_others_doors(client: httpx.AsyncClient) -> None:
    person_a = await _family_with_person(client, A_FAMILY, A_PERSON)
    family_cookie = client.cookies.get("blinder_family")
    phone_a = await _phone(client, A_PERSON)

    # The family cookie alone: no team token, no team HLS, no team WebSocket data.
    assert (await client.post("/api/livekit/token", json={"user_id": person_a})).status_code == 401
    assert (await client.get(f"/api/live/hls/{person_a}/index.m3u8")).status_code == 401
    assert (await client.get("/api/status")).status_code == 401

    # The team cookie alone: the family routes say "sign in" (no family member behind it).
    client.cookies.clear()
    assert (await client.post("/api/auth/login", json={"password": "pw-for-tests"})).status_code == 200
    assert (await client.post(f"/api/family/people/{person_a}/live-token")).status_code == 401
    assert (await client.get(f"/api/family/people/{person_a}/hls/index.m3u8")).status_code == 401

    # A phone's token is not a family session either, even the person's own phone.
    client.cookies.clear()
    r = await client.post(f"/api/family/people/{person_a}/live-token", headers=phone_a)
    assert r.status_code == 401

    # A made-up family cookie for another account does not verify.
    wrong_secret = "not-the-secret-but-long-enough-for-hs256!"
    forged = jwt.encode({"sub": f"family:{uuid.uuid4()}"}, wrong_secret, algorithm="HS256")
    client.cookies.set("blinder_family", forged)
    assert (await client.post(f"/api/family/people/{person_a}/live-token")).status_code == 401
    assert family_cookie  # the real one worked above (registration)


@pytest.mark.integration
async def test_family_hls_replay_is_for_linked_people_only(
    client: httpx.AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    from fastapi import Response

    from blinder.api.routes import family as family_routes

    asked: list[uuid.UUID] = []

    async def fake_proxy(user_id: uuid.UUID, name: str, query: str) -> Response:
        asked.append(user_id)
        return Response(b"#EXTM3U\n", media_type="application/vnd.apple.mpegurl")

    monkeypatch.setattr(family_routes, "proxy_hls", fake_proxy)
    person_b = await _family_with_person(client, B_FAMILY, B_PERSON)
    person_a = await _family_with_person(client, A_FAMILY, A_PERSON)
    r = await client.get(f"/api/family/people/{person_a}/hls/index.m3u8")
    assert r.status_code == 200 and r.content.startswith(b"#EXTM3U")
    assert (await client.get(f"/api/family/people/{person_b}/hls/index.m3u8")).status_code == 404
    assert asked == [uuid.UUID(person_a)]  # B's stream was never even asked for


@pytest.mark.integration
async def test_no_live_video_after_the_plan_ends_or_for_a_disabled_family_account(
    client: httpx.AsyncClient, services: Any
) -> None:
    person_a = await _family_with_person(client, A_FAMILY, A_PERSON)
    card = {"card_brand": "visa", "card_last4": "4242"}
    assert (await client.post(f"/api/family/people/{person_a}/checkout", json=card)).status_code == 200
    assert (await client.post(f"/api/family/people/{person_a}/live-token")).status_code == 200
    async with services.db.session() as s:
        past = datetime.now(UTC) - timedelta(minutes=1)
        await s.execute(
            update(Subscription).values(status="canceled", current_period_end=past, trial_ends_at=past)
        )
    assert (await client.post(f"/api/family/people/{person_a}/live-token")).status_code == 402
    assert (await client.get(f"/api/family/people/{person_a}/hls/index.m3u8")).status_code == 402

    async with services.db.session() as s:
        await s.execute(
            update(User).where(User.email == A_FAMILY["email"]).values(disabled_at=datetime.now(UTC))
        )
    assert (await client.post(f"/api/family/people/{person_a}/live-token")).status_code == 401


@pytest.mark.integration
async def test_a_phone_is_only_read_in_its_own_room_and_while_its_plan_runs(
    client: httpx.AsyncClient, services: Any
) -> None:
    from blinder.db.models import Device

    person_a = uuid.UUID(await _family_with_person(client, A_FAMILY, A_PERSON))
    person_b = uuid.UUID(await _family_with_person(client, B_FAMILY, B_PERSON))
    await _phone(client, A_PERSON)
    async with services.db.session() as s:
        device_a = (await s.execute(Device.__table__.select().where(Device.user_id == person_a))).first().id
    identity = f"phone-{device_a}"
    assert await phone_account(services.db, identity, person_room(person_a)) == (device_a, person_a)
    # A's phone found in B's room (it could only get there with a token the server never issues):
    # never recorded there, never packaged, never sent to Claude.
    assert await phone_account(services.db, identity, person_room(person_b)) is None
    assert await phone_account(services.db, identity, "blinder") is None
    assert await phone_account(services.db, "dashboard-1", person_room(person_a)) is None

    # The plan ended (canceled, period over): the ingest stops reading it within RECHECK_SECONDS,
    # although the phone's LiveKit token would still be valid for hours.
    async with services.db.session() as s:
        past = datetime.now(UTC) - timedelta(minutes=1)
        s.add(
            Subscription(
                person_user_id=person_a,
                status="canceled",
                trial_ends_at=past,
                current_period_end=past,
                created_at=past - timedelta(days=7),
            )
        )
    assert await phone_account(services.db, identity, person_room(person_a)) is None
    async with services.db.session() as s:
        await s.execute(
            update(Subscription)
            .where(Subscription.person_user_id == person_a)
            .values(status="active", current_period_end=datetime.now(UTC) + timedelta(days=30))
        )
    assert await phone_account(services.db, identity, person_room(person_a)) == (device_a, person_a)


@pytest.mark.integration
async def test_signing_out_removes_the_phone_from_its_own_room(
    client: httpx.AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    from livekit import api

    removed: list[tuple[str, str]] = []

    class FakeRoomService:
        async def remove_participant(self, who: Any) -> None:
            removed.append((who.room, who.identity))

    class FakeLiveKitAPI:
        def __init__(self, *_: Any) -> None:
            self.room = FakeRoomService()

        async def aclose(self) -> None:
            return None

    monkeypatch.setattr(api, "LiveKitAPI", FakeLiveKitAPI)
    person_a = await _family_with_person(client, A_FAMILY, A_PERSON)
    phone_a = await _phone(client, A_PERSON)
    identity = (await client.post("/api/livekit/token", headers=phone_a)).json()["identity"]
    assert (await client.post("/api/account/signout", headers=phone_a)).status_code == 204
    assert removed == [(f"person-{person_a}", identity)]
