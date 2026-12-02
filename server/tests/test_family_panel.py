"""The family panel end to end (Postgres): the phone reports its status and location, fetches the
family's messages, says them and replies; the family sees the status, the trail, its places with
left/arrived alerts, the conversation, the daily summary and the calm notifications. Phone offline /
back once, low battery once per discharge, retention, and family isolation (IDOR) on every route."""

from __future__ import annotations

import json
import math
import uuid
from collections.abc import AsyncIterator, Callable
from datetime import UTC, datetime, time, timedelta
from typing import Any

import httpx
import pytest
from fastapi import FastAPI
from sqlalchemy import func, select

from blinder.api.app import create_app
from blinder.db.models import (
    DailySummary,
    DeviceStatus,
    FamilyMessage,
    FamilyNotification,
    FamilyPlace,
    PersonLocation,
    Question,
)
from blinder.familypanel import jobs, service
from blinder.familypanel.summary import family_zone, today

pytestmark = pytest.mark.integration

NADIA = {"name": "Nadia Haddad", "email": "nadia@example.com", "password": "family-pass-1"}
GEORGES = {"name": "Georges Haddad", "relationship": "parent", "email": "georges@example.com",
           "password": "person-pass-1"}  # fmt: skip
RITA = {"name": "Rita Khoury", "email": "rita@example.com", "password": "family-pass-2"}
SAMI = {"name": "Sami Khoury", "relationship": "parent", "email": "sami@example.com",
        "password": "person-pass-2"}  # fmt: skip

HOME = (33.8938, 35.5018)
STATUS = {
    "battery_level": 0.62,
    "battery_state": "unplugged",
    "camera_on": True,
    "streaming": True,
    "thermal": "nominal",
    "network": "wifi",
    "app_version": "1.4 (27)",
}


@pytest.fixture
async def app(services: Any) -> AsyncIterator[FastAPI]:
    application = create_app(services.settings, services=services)
    async with application.router.lifespan_context(application):
        yield application


@pytest.fixture
async def new_client(app: FastAPI) -> AsyncIterator[Callable[[], httpx.AsyncClient]]:
    clients: list[httpx.AsyncClient] = []

    def make() -> httpx.AsyncClient:
        c = httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test")
        clients.append(c)
        return c

    yield make
    for c in clients:
        await c.aclose()


async def family_with_person(
    browser: httpx.AsyncClient, family: dict[str, str], person: dict[str, str]
) -> tuple[str, dict[str, str]]:
    """Sign up on the website, add the person, sign the person in on an iPhone.
    Returns (person id, the phone's auth header)."""
    assert (await browser.post("/api/family/register", json=family)).status_code == 201
    r = await browser.post("/api/family/people", json=person)
    assert r.status_code == 201, r.text
    person_id = str(r.json()["id"])
    phone = await browser.post(
        "/api/account/signin",
        json={"email": person["email"], "password": person["password"], "device_name": "iPhone 16"},
    )
    assert phone.status_code == 200, phone.text
    return person_id, {"Authorization": f"Bearer {phone.json()['token']}"}


def point(meters_north: float, minutes_ago: float, accuracy: float = 10.0) -> dict[str, Any]:
    lat = HOME[0] + math.degrees(meters_north / 6_371_008.8)
    at = datetime.now(UTC) - timedelta(minutes=minutes_ago)
    return {"latitude": lat, "longitude": HOME[1], "accuracy_m": accuracy, "recorded_at": at.isoformat()}


async def kinds(services: Any) -> list[str]:
    async with services.db.session() as s:
        rows = await s.execute(select(FamilyNotification.kind).order_by(FamilyNotification.created_at))
        return [r[0] for r in rows]


# ---------------------------------------------------------------------- status, offline, battery
async def test_status_card_and_phone_offline_then_back(
    new_client: Callable[[], httpx.AsyncClient], services: Any
) -> None:
    nadia = new_client()
    person_id, phone = await family_with_person(nadia, NADIA, GEORGES)

    r = await nadia.get(f"/api/family/people/{person_id}/status")
    assert r.status_code == 200 and r.json() == {"devices": []}

    r = await nadia.post("/api/device/status", json=STATUS, headers=phone)
    assert r.status_code == 204, r.text
    devices = (await nadia.get(f"/api/family/people/{person_id}/status")).json()["devices"]
    assert len(devices) == 1
    d = devices[0]
    assert d["device_name"] == "iPhone 16" and d["online"] is True
    assert (d["battery_level"], d["battery_state"], d["network"], d["thermal"]) == (
        0.62,
        "unplugged",
        "wifi",
        "nominal",
    )
    assert d["camera_on"] is True and d["streaming"] is True and d["app_version"] == "1.4 (27)"

    # 9 minutes of silence: nothing; 11 minutes: one "phone offline", never twice.
    now = datetime.now(UTC)
    assert await service.check_offline(services.db, now + timedelta(minutes=9)) == 0
    assert await service.check_offline(services.db, now + timedelta(minutes=11)) == 1
    assert await service.check_offline(services.db, now + timedelta(minutes=12)) == 0
    notes = (await nadia.get("/api/family/notifications")).json()
    assert [n["kind"] for n in notes] == ["phone_offline"]
    assert notes[0]["person"] == {"id": person_id, "name": "Georges Haddad"}
    assert notes[0]["details"]["device_name"] == "iPhone 16"

    # It reports again: "phone back" once, and the mark is cleared.
    assert (await nadia.post("/api/device/status", json=STATUS, headers=phone)).status_code == 204
    assert (await nadia.post("/api/device/status", json=STATUS, headers=phone)).status_code == 204
    assert sorted(await kinds(services)) == ["phone_back", "phone_offline"]  # "offline" was in the future
    async with services.db.session() as s:
        assert (await s.execute(select(DeviceStatus.offline_alerted_at))).scalar_one() is None


async def test_a_phone_not_in_use_is_never_offline(
    new_client: Callable[[], httpx.AsyncClient], services: Any
) -> None:
    nadia = new_client()
    _, phone = await family_with_person(nadia, NADIA, GEORGES)
    idle = {**STATUS, "camera_on": False, "streaming": False}
    assert (await nadia.post("/api/device/status", json=idle, headers=phone)).status_code == 204
    assert await service.check_offline(services.db, datetime.now(UTC) + timedelta(minutes=30)) == 0
    # ...and a silence older than the lookback (a long server stop) is not announced either
    assert (await nadia.post("/api/device/status", json=STATUS, headers=phone)).status_code == 204
    assert await service.check_offline(services.db, datetime.now(UTC) + timedelta(hours=7)) == 0


async def test_low_battery_once_per_discharge(
    new_client: Callable[[], httpx.AsyncClient], services: Any
) -> None:
    nadia = new_client()
    _, phone = await family_with_person(nadia, NADIA, GEORGES)

    async def report(level: float, state: str = "unplugged") -> None:
        body = {**STATUS, "battery_level": level, "battery_state": state}
        assert (await nadia.post("/api/device/status", json=body, headers=phone)).status_code == 204

    for level in (0.30, 0.16, 0.15, 0.12, 0.16, 0.10):  # 15 % reached once; the wobble back up is ignored
        await report(level)
    assert await kinds(services) == ["low_battery"]
    await report(0.11, "charging")  # plugged in: the next discharge may warn again
    await report(0.40, "full")
    await report(0.14)
    await report(0.09)
    assert await kinds(services) == ["low_battery", "low_battery"]
    notes = (await nadia.get("/api/family/notifications")).json()
    assert notes[0]["details"]["battery_level"] == 0.14
    await report(0.05, "unknown")  # an unknown state never warns
    assert len(await kinds(services)) == 2


# ---------------------------------------------------------------------- places and the geofence
async def test_left_and_arrived_once_per_crossing(
    new_client: Callable[[], httpx.AsyncClient], services: Any
) -> None:
    nadia = new_client()
    person_id, phone = await family_with_person(nadia, NADIA, GEORGES)
    base = f"/api/family/people/{person_id}"

    # Earlier today, before the place existed, Georges went out and came back: never announced.
    old = [point(900, 14), point(900, 13), point(10, 12), point(10, 11)]
    assert (await nadia.post("/api/device/location", json={"points": old}, headers=phone)).status_code == 204

    r = await nadia.post(
        f"{base}/places",
        json={"name": "Home", "kind": "home", "latitude": HOME[0], "longitude": HOME[1], "radius_m": 150},
    )
    assert r.status_code == 201, r.text
    home = r.json()
    assert home["is_inside"] is None and home["notify_leave"] and home["notify_arrive"]

    # The place was drawn with no recent fix: only fixes from now on count (the phone's clock may be
    # a little ahead, up to 2 minutes is kept as sent).
    async def send(*points: dict[str, Any]) -> None:
        r = await nadia.post("/api/device/location", json={"points": list(points)}, headers=phone)
        assert r.status_code == 204, r.text

    await send(point(20, -0.1))  # first clear fix: learns "inside", silently
    places = (await nadia.get(f"{base}/places")).json()["places"]
    assert places[0]["is_inside"] is True and await kinds(services) == []

    await send(point(600, -0.2))  # one fix outside: not yet
    await send(point(160, -0.3))  # near the edge: says nothing
    assert await kinds(services) == []
    await send(point(650, -0.4))  # second clear fix outside: left, once
    await send(point(700, -0.5), point(800, -0.6))
    assert await kinds(services) == ["left_place"]

    await send(point(30, -0.7), point(10, -0.8))  # two fixes inside in one batch: arrived
    assert await kinds(services) == ["left_place", "arrived_place"]
    notes = (await nadia.get("/api/family/notifications")).json()
    assert [n["kind"] for n in notes] == ["arrived_place", "left_place"]
    assert notes[0]["place_name"] == "Home" and notes[0]["details"]["place_kind"] == "home"

    # Arrivals off: the state still follows, without a notice.
    r = await nadia.patch(f"{base}/places/{home['id']}", json={"notify_arrive": False})
    assert r.status_code == 200 and r.json()["notify_arrive"] is False and r.json()["is_inside"] is True
    await send(point(900, -0.9), point(900, -1.0))
    await send(point(5, -1.1), point(5, -1.2))
    assert await kinds(services) == ["left_place", "arrived_place", "left_place"]

    # Today's trail and the latest fix
    since = (datetime.now(UTC) - timedelta(minutes=20)).isoformat()
    trail = (await nadia.get(f"{base}/locations", params={"since": since})).json()
    assert len(trail["points"]) == 16
    assert trail["latest"]["recorded_at"] == trail["points"][-1]["recorded_at"]
    assert trail["latest"]["accuracy_m"] == 10.0


async def test_save_where_they_are_now_learns_inside_and_edits_relearn(
    new_client: Callable[[], httpx.AsyncClient], services: Any
) -> None:
    nadia = new_client()
    person_id, phone = await family_with_person(nadia, NADIA, GEORGES)
    base = f"/api/family/people/{person_id}"
    r = await nadia.post("/api/device/location", json={"points": [point(0, 1)]}, headers=phone)
    assert r.status_code == 204
    latest = (await nadia.get(f"{base}/locations")).json()["latest"]

    r = await nadia.post(
        f"{base}/places",
        json={
            "name": "Clinic",
            "kind": "health",
            "latitude": latest["latitude"],
            "longitude": latest["longitude"],
        },
    )
    assert r.status_code == 201 and r.json()["is_inside"] is True and r.json()["radius_m"] == 150
    place_id = r.json()["id"]

    # Moving it far away: learned again ("outside"), no "left" notice
    r = await nadia.patch(
        f"{base}/places/{place_id}", json={"latitude": HOME[0] + 0.05, "name": "  New clinic "}
    )
    assert r.status_code == 200 and r.json()["is_inside"] is False and r.json()["name"] == "New clinic"
    assert await kinds(services) == []
    assert (await nadia.patch(f"{base}/places/{place_id}", json={"radius_m": 10})).status_code == 422
    assert (await nadia.delete(f"{base}/places/{place_id}")).status_code == 204
    assert (await nadia.delete(f"{base}/places/{place_id}")).status_code == 404
    assert (await nadia.get(f"{base}/places")).json() == {"places": []}


async def test_old_and_future_fixes(new_client: Callable[[], httpx.AsyncClient], services: Any) -> None:
    nadia = new_client()
    _, phone = await family_with_person(nadia, NADIA, GEORGES)
    old = point(0, 60 * 49)  # older than 48 h: dropped
    future = point(0, -60)  # an hour ahead: clamped to now
    r = await nadia.post("/api/device/location", json={"points": [old, future]}, headers=phone)
    assert r.status_code == 204
    async with services.db.session() as s:
        times = (await s.execute(select(PersonLocation.recorded_at))).scalars().all()
    assert len(times) == 1 and times[0] <= datetime.now(UTC)
    r = await nadia.post("/api/device/location", json={"points": [{**old, "latitude": 95}]}, headers=phone)
    assert r.status_code == 422


# ---------------------------------------------------------------------- messages
async def test_message_round_trip(new_client: Callable[[], httpx.AsyncClient], services: Any) -> None:
    nadia = new_client()
    person_id, phone = await family_with_person(nadia, NADIA, GEORGES)
    base = f"/api/family/people/{person_id}/messages"

    r = await nadia.post(base, json={"text": "  Dinner is ready, come down when you can.  "})
    assert r.status_code == 201, r.text
    sent = r.json()
    assert sent["text"] == "Dinner is ready, come down when you can." and sent["mine"] is True
    assert sent["direction"] == "to_person" and sent["language"] == "en" and sent["delivered_at"] is None
    r = await nadia.post(base, json={"text": "العشاء جاهز"})
    assert r.json()["language"] == "ar"
    assert (await nadia.post(base, json={"text": "x" * 501})).status_code == 422
    assert (await nadia.post(base, json={"text": "   "})).status_code == 422

    got = (await nadia.get("/api/device/messages", headers=phone)).json()["messages"]
    assert [m["text"] for m in got] == ["Dinner is ready, come down when you can.", "العشاء جاهز"]
    assert got[0]["from_name"] == "Nadia" and got[0]["language"] == "en" and got[1]["language"] == "ar"
    assert set(got[0]) == {"id", "text", "from_name", "language", "created_at"}
    assert (await nadia.get("/api/device/messages", headers=phone)).json() == {"messages": []}

    r = await nadia.post(f"/api/device/messages/{got[0]['id']}/spoken", headers=phone)
    assert r.status_code == 204
    assert (await nadia.post(f"/api/device/messages/{uuid.uuid4()}/spoken", headers=phone)).status_code == 404

    r = await nadia.post(
        "/api/device/messages/reply",
        json={"text": "Coming in two minutes.", "language": "en", "in_reply_to": got[1]["id"]},
        headers=phone,
    )
    assert r.status_code == 201 and uuid.UUID(r.json()["id"])

    thread = (await nadia.get(base)).json()["messages"]
    assert [m["direction"] for m in thread] == ["to_person", "to_person", "from_person"]
    first, second, reply = thread
    assert first["delivered_at"] and first["spoken_at"] and second["spoken_at"]  # replying = heard it
    assert reply["text"] == "Coming in two minutes." and reply["mine"] is False
    assert reply["sender_name"] == "Georges Haddad" and reply["read_at"] is None
    assert (await nadia.post(f"{base}/read")).json() == {"marked": 1}
    assert (await nadia.post(f"{base}/read")).json() == {"marked": 0}
    assert (await nadia.get(base)).json()["messages"][-1]["read_at"] is not None
    assert len((await nadia.get(f"{base}?limit=2")).json()["messages"]) == 2


# ---------------------------------------------------------------------- daily summary
async def test_daily_summary_from_kept_data_without_safe(
    new_client: Callable[[], httpx.AsyncClient], services: Any, fake_llm: Any
) -> None:
    nadia = new_client()
    person_id, phone = await family_with_person(nadia, NADIA, GEORGES)
    base = f"/api/family/people/{person_id}/summaries"

    # Nothing happened yet: a plain line, and Claude is not asked.
    r = await nadia.post(base, json={})
    assert r.status_code == 200, r.text
    assert r.json()["model"] == "template" and "Nothing was recorded" in r.json()["summary"]
    assert fake_llm.calls == []

    await nadia.post(
        f"/api/family/people/{person_id}/places",
        json={"name": "Home", "kind": "home", "latitude": HOME[0], "longitude": HOME[1]},
    )
    await nadia.post("/api/device/location", json={"points": [point(10, 3), point(15, 2)]}, headers=phone)
    await nadia.post(f"/api/family/people/{person_id}/messages", json={"text": "Lunch at one?"})
    async with services.db.session() as s:
        s.add(
            Question(
                id=uuid.uuid4(),
                asked_at=datetime.now(UTC) - timedelta(minutes=1),
                user_id=uuid.UUID(person_id),
                language="en",
                question="What does this sign say?",
                answer="It says Pharmacy, open until 8.",
                intent="read",
                confidence=0.9,
                said_not_sure=False,
            )
        )
    fake_llm.answer = "Georges asked what a sign said. He is safe at home. He spent time at Home."
    r = await nadia.post(base, json={"language": "fr"})
    assert r.status_code == 200, r.text
    summary = r.json()
    assert summary["summary"] == "Georges asked what a sign said. He spent time at Home."
    assert summary["language"] == "fr" and summary["model"] != "template"
    stats = summary["stats"]
    assert stats["questions"] == 1 and stats["messages"] == 1 and stats["places_visited"] == ["Home"]
    assert stats["minutes_active"] >= 2 and stats["danger_alerts"] == 0

    call = fake_llm.calls[-1]
    facts = json.loads(call["content"][0]["text"])
    assert facts["questions"][0]["question"] == "What does this sign say?"
    assert facts["places_visited"][0]["place"] == "Home"
    assert not any(c.get("type") == "image" for c in call["content"])  # never frames

    listed = (await nadia.get(base)).json()
    assert listed["today"] == today(datetime.now(UTC)).isoformat()
    assert [x["day"] for x in listed["summaries"]] == [listed["today"]]
    assert listed["summaries"][0]["summary"] == summary["summary"]


async def test_evening_summaries_once_for_people_with_activity(
    new_client: Callable[[], httpx.AsyncClient], services: Any, fake_llm: Any
) -> None:
    nadia = new_client()
    person_id, phone = await family_with_person(nadia, NADIA, GEORGES)
    rita = new_client()
    await family_with_person(rita, RITA, SAMI)  # Sami did nothing today: no summary
    await nadia.post("/api/device/location", json={"points": [point(0, 1)]}, headers=phone)
    fake_llm.answer = "Georges used Sighter briefly."

    zone = family_zone()
    day = today(datetime.now(UTC))
    afternoon = datetime.combine(day, time(15, 0), zone).astimezone(UTC)
    evening = datetime.combine(day, time(21, 45), zone).astimezone(UTC)
    model = services.settings.claude_model_main
    assert await jobs.write_due_summaries(services.db, fake_llm, model, afternoon) == 0
    assert await jobs.write_due_summaries(services.db, fake_llm, model, evening) == 1
    assert await jobs.write_due_summaries(services.db, fake_llm, model, evening) == 0
    async with services.db.session() as s:
        rows = (await s.execute(select(DailySummary))).scalars().all()
    assert [(str(r.person_user_id), r.summary) for r in rows] == [
        (person_id, "Georges used Sighter briefly.")
    ]


# ---------------------------------------------------------------------- retention
async def test_retention_keeps_48_hours_and_30_days(
    new_client: Callable[[], httpx.AsyncClient], services: Any
) -> None:
    nadia = new_client()
    person_id, _ = await family_with_person(nadia, NADIA, GEORGES)
    pid = uuid.UUID(person_id)
    now = datetime.now(UTC)
    async with services.db.session() as s:
        for hours in (1, 47, 49):
            s.add(
                PersonLocation(
                    person_user_id=pid,
                    latitude=HOME[0],
                    longitude=HOME[1],
                    recorded_at=now - timedelta(hours=hours),
                )
            )
        for days in (1, 29, 31):
            at = now - timedelta(days=days)
            s.add(FamilyNotification(person_user_id=pid, kind="phone_back", created_at=at))
            s.add(FamilyMessage(person_user_id=pid, direction="to_person", text="hi", created_at=at))
            s.add(DailySummary(person_user_id=pid, day=at.date(), summary="x", stats={}))
    counts = await service.delete_old_rows(services.db, now)
    assert counts == {"locations": 1, "notifications": 1, "messages": 1, "summaries": 1}
    await jobs.family_panel_retention(services.db, now, force=True)  # the cleanup job's call: idempotent
    async with services.db.session() as s:
        for model in (PersonLocation, FamilyNotification, FamilyMessage, DailySummary):
            assert (await s.execute(select(func.count()).select_from(model))).scalar_one() == 2


# ---------------------------------------------------------------------- isolation (IDOR)
async def test_a_family_never_reaches_someone_elses_person(
    new_client: Callable[[], httpx.AsyncClient], services: Any
) -> None:
    nadia, rita, nobody = new_client(), new_client(), new_client()
    georges_id, georges_phone = await family_with_person(nadia, NADIA, GEORGES)
    sami_id, sami_phone = await family_with_person(rita, RITA, SAMI)
    g = f"/api/family/people/{georges_id}"

    # Georges has data of every kind
    assert (await nadia.post("/api/device/status", json=STATUS, headers=georges_phone)).status_code == 204
    await nadia.post(
        "/api/device/location", json={"points": [point(0, 2), point(0, 1)]}, headers=georges_phone
    )
    place = (
        await nadia.post(f"{g}/places", json={"name": "Home", "latitude": HOME[0], "longitude": HOME[1]})
    ).json()
    message = (await nadia.post(f"{g}/messages", json={"text": "Hello Dad"})).json()
    await nadia.post(f"{g}/summaries", json={})
    await service.check_offline(services.db, datetime.now(UTC) + timedelta(minutes=11))

    # Rita (signed in, linked to Sami only): 404 on every one of Georges's routes
    for method, path, body in [
        ("GET", f"{g}/status", None),
        ("GET", f"{g}/locations", None),
        ("GET", f"{g}/places", None),
        ("POST", f"{g}/places", {"name": "Trap", "latitude": 1, "longitude": 1}),
        ("PATCH", f"{g}/places/{place['id']}", {"name": "Mine now"}),
        ("DELETE", f"{g}/places/{place['id']}", None),
        ("GET", f"{g}/messages", None),
        ("POST", f"{g}/messages", {"text": "hi"}),
        ("POST", f"{g}/messages/read", None),
        ("GET", f"{g}/summaries", None),
        ("POST", f"{g}/summaries", {}),
    ]:
        r = await rita.request(method, path, json=body)
        assert r.status_code == 404, (method, path, r.status_code)
        r = await nobody.request(method, path, json=body)
        assert r.status_code == 401, (method, path, r.status_code)

    # ...and through her own person's path, Georges's place is still not hers
    s_path = f"/api/family/people/{sami_id}/places/{place['id']}"
    assert (await rita.patch(s_path, json={"name": "Mine"})).status_code == 404
    assert (await rita.delete(s_path)).status_code == 404
    assert (await rita.get("/api/family/notifications")).json() == []
    assert (await nobody.get("/api/family/notifications")).status_code == 401

    # Sami's phone cannot fetch, say or answer Georges's messages
    assert (await rita.get("/api/device/messages", headers=sami_phone)).json() == {"messages": []}
    r = await rita.post(f"/api/device/messages/{message['id']}/spoken", headers=sami_phone)
    assert r.status_code == 404
    await rita.post(
        "/api/device/messages/reply", json={"text": "hi", "in_reply_to": message["id"]}, headers=sami_phone
    )

    # Nothing of Georges's changed
    async with services.db.session() as s:
        stored = await s.get(FamilyPlace, uuid.UUID(place["id"]))
        assert stored is not None and stored.name == "Home"
        msg = await s.get(FamilyMessage, uuid.UUID(message["id"]))
        assert msg is not None and msg.spoken_at is None and msg.delivered_at is None
    assert [n["person"]["id"] for n in (await nadia.get("/api/family/notifications")).json()] == [georges_id]
    assert len((await nadia.get(f"{g}/messages")).json()["messages"]) == 1

    # The phone routes need a signed-in phone
    for method, path in [
        ("POST", "/api/device/status"),
        ("POST", "/api/device/location"),
        ("GET", "/api/device/messages"),
        ("POST", "/api/device/messages/reply"),
    ]:
        assert (await nobody.request(method, path, json={})).status_code == 401
