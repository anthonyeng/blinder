"""Danger alerts: the phone raises one, the linked family sees it (snapshot, map), acknowledges it,
the person cancels it. Family isolation, the 60 s duplicate rule, the snapshot JPEG check, the
location rules, the team dashboard list, the WebSocket event and the 7-day snapshot cleanup."""

from __future__ import annotations

import asyncio
import base64
import io
import uuid
from collections.abc import AsyncIterator, Callable
from datetime import UTC, datetime, timedelta
from typing import Any

import httpx
import pytest
from fastapi import FastAPI
from PIL import Image
from sqlalchemy import func, select, update

from blinder.api.app import create_app
from blinder.cleanup.retention import RetentionJob
from blinder.db.models import DangerAlert
from tests.conftest import _tiny_jpeg

pytestmark = pytest.mark.integration

NADIA = {"name": "Nadia Haddad", "email": "nadia@example.com", "password": "family-pass-1"}
GEORGES = {"name": "Georges Haddad", "relationship": "parent", "email": "georges@example.com",
           "password": "person-pass-1"}  # fmt: skip
OTHER_FAMILY = {"name": "Rita Khoury", "email": "rita@example.com", "password": "family-pass-2"}
OTHER_PERSON = {"name": "Sami Khoury", "relationship": "parent", "email": "sami@example.com",
                "password": "person-pass-2"}  # fmt: skip


def b64(data: bytes) -> str:
    return base64.b64encode(data).decode()


def png() -> bytes:
    buffer = io.BytesIO()
    Image.new("RGB", (32, 32), (10, 200, 10)).save(buffer, format="PNG")
    return buffer.getvalue()


@pytest.fixture
async def app(services: Any) -> AsyncIterator[FastAPI]:
    application = create_app(services.settings, services=services)
    async with application.router.lifespan_context(application):
        yield application


@pytest.fixture
async def new_client(app: FastAPI) -> AsyncIterator[Callable[[], httpx.AsyncClient]]:
    """Each browser (family member, team dashboard) gets its own client, so its own cookies."""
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
    """The family member signs up on the website and adds the person, who signs in on the
    iPhone. Returns (person id, the phone's auth header)."""
    assert (await browser.post("/api/family/register", json=family)).status_code == 201
    r = await browser.post("/api/family/people", json=person)
    assert r.status_code == 201, r.text
    person_id = str(r.json()["id"])
    phone = await browser.post(
        "/api/account/signin",
        json={"email": person["email"], "password": person["password"], "device_name": "iPhone"},
    )
    assert phone.status_code == 200, phone.text
    return person_id, {"Authorization": f"Bearer {phone.json()['token']}"}


async def raise_alert(browser: httpx.AsyncClient, phone: dict[str, str], **body: Any) -> httpx.Response:
    return await browser.post("/api/danger-alerts", json={"kind": "sos", **body}, headers=phone)


async def count_alerts(services: Any) -> int:
    async with services.db.session() as s:
        return int((await s.execute(select(func.count()).select_from(DangerAlert))).scalar_one())


# ---------------------------------------------------------------------- the whole story
async def test_phone_alert_family_sees_it_acks_and_person_cancels(
    new_client: Callable[[], httpx.AsyncClient], services: Any
) -> None:
    nadia = new_client()
    person_id, phone = await family_with_person(nadia, NADIA, GEORGES)
    jpeg = _tiny_jpeg()

    r = await raise_alert(
        nadia,
        phone,
        kind="fall",
        trigger="no_answer",
        details={"impact_g": 3.1, "asked_are_you_ok": True},
        snapshot_jpeg=b64(jpeg),
        latitude=33.8938,
        longitude=35.5018,
        accuracy_m=12.5,
    )
    assert r.status_code == 201, r.text
    created = r.json()
    assert set(created) == {"id", "status", "created_at"} and created["status"] == "open"
    alert_id = created["id"]

    alerts = (await nadia.get("/api/family/alerts")).json()
    assert isinstance(alerts, list) and len(alerts) == 1
    a = alerts[0]
    assert a["id"] == alert_id and a["person"] == {"id": person_id, "name": "Georges Haddad"}
    assert a["kind"] == "fall" and a["trigger"] == "no_answer" and a["details"]["impact_g"] == 3.1
    assert a["status"] == "open" and a["acknowledged_at"] is None and a["acknowledged_by_name"] is None
    assert a["has_snapshot"] is True and a["accuracy_m"] == 12.5
    assert (a["latitude"], a["longitude"]) == (33.8938, 35.5018)
    assert a["maps_url"] == "https://maps.google.com/?q=33.893800,35.501800"

    snap = await nadia.get(f"/api/family/alerts/{alert_id}/snapshot")
    assert snap.status_code == 200 and snap.headers["content-type"] == "image/jpeg"
    assert snap.content == jpeg
    async with services.db.session() as s:
        row = await s.get(DangerAlert, uuid.UUID(alert_id))
    assert row is not None and row.snapshot_key == f"danger/{person_id}/{alert_id}.jpg"

    acked = await nadia.post(f"/api/family/alerts/{alert_id}/ack")
    assert acked.status_code == 200
    body = acked.json()
    assert body["status"] == "acknowledged" and body["acknowledged_by_name"] == "Nadia Haddad"
    assert body["acknowledged_at"] is not None and body["acknowledged_by_me"] is True

    # The person says "I'm OK" after Nadia took it: it shows as cancelled, and who was on it stays.
    r = await nadia.post(f"/api/danger-alerts/{alert_id}/cancel", headers=phone)
    assert r.status_code == 200 and r.json() == {"id": alert_id, "status": "cancelled"}
    a = (await nadia.get("/api/family/alerts")).json()[0]
    assert a["status"] == "cancelled" and a["cancelled_at"] is not None
    assert a["acknowledged_by_name"] == "Nadia Haddad"

    # A cancelled alert stays cancelled: "I'm on it" no longer changes it, nor a second cancel.
    again = await nadia.post(f"/api/family/alerts/{alert_id}/ack")
    assert again.status_code == 200 and again.json()["status"] == "cancelled"
    r = await nadia.post(f"/api/danger-alerts/{alert_id}/cancel", headers=phone)
    assert r.json()["status"] == "cancelled"


async def test_cancel_an_open_alert_and_newest_first(new_client: Callable[[], httpx.AsyncClient]) -> None:
    nadia = new_client()
    _, phone = await family_with_person(nadia, NADIA, GEORGES)
    first = (await raise_alert(nadia, phone, kind="not_moving", details={"minutes": 15})).json()["id"]
    second = (await raise_alert(nadia, phone, kind="camera_danger", trigger="vehicle_approaching")).json()
    r = await nadia.post(f"/api/danger-alerts/{first}/cancel", headers=phone)
    assert r.json() == {"id": first, "status": "cancelled"}
    alerts = (await nadia.get("/api/family/alerts?limit=20")).json()
    assert [a["id"] for a in alerts] == [second["id"], first]
    assert alerts[1]["status"] == "cancelled" and alerts[1]["acknowledged_at"] is None
    assert len((await nadia.get("/api/family/alerts?limit=1")).json()) == 1
    assert (await nadia.get("/api/family/alerts?limit=0")).status_code == 422


# ---------------------------------------------------------------------- who sees what
async def test_a_family_member_never_sees_or_acks_another_persons_alert(
    new_client: Callable[[], httpx.AsyncClient],
) -> None:
    nadia, rita = new_client(), new_client()
    _, georges_phone = await family_with_person(nadia, NADIA, GEORGES)
    _, sami_phone = await family_with_person(rita, OTHER_FAMILY, OTHER_PERSON)

    georges_alert = (await raise_alert(nadia, georges_phone, snapshot_jpeg=b64(_tiny_jpeg()))).json()["id"]
    sami_alert = (await raise_alert(rita, sami_phone)).json()["id"]

    assert [a["id"] for a in (await nadia.get("/api/family/alerts")).json()] == [georges_alert]
    assert [a["id"] for a in (await rita.get("/api/family/alerts")).json()] == [sami_alert]

    # Rita cannot reach Georges's alert in any way, and nothing changes.
    assert (await rita.get(f"/api/family/alerts/{georges_alert}/snapshot")).status_code == 404
    assert (await rita.post(f"/api/family/alerts/{georges_alert}/ack")).status_code == 404
    assert (await nadia.get("/api/family/alerts")).json()[0]["status"] == "open"
    # Sami's phone cannot cancel Georges's alert either.
    r = await rita.post(f"/api/danger-alerts/{georges_alert}/cancel", headers=sami_phone)
    assert r.status_code == 404
    assert (await nadia.get("/api/family/alerts")).json()[0]["status"] == "open"
    # An unknown id is a 404 too.
    assert (await nadia.post(f"/api/family/alerts/{uuid.uuid4()}/ack")).status_code == 404


async def test_who_may_call_what(new_client: Callable[[], httpx.AsyncClient]) -> None:
    nadia, anonymous, team = new_client(), new_client(), new_client()
    _, phone = await family_with_person(nadia, NADIA, GEORGES)
    alert_id = (await raise_alert(nadia, phone, snapshot_jpeg=b64(_tiny_jpeg()))).json()["id"]

    assert (await anonymous.post("/api/danger-alerts", json={"kind": "sos"})).status_code == 401
    assert (await anonymous.post(f"/api/danger-alerts/{alert_id}/cancel")).status_code == 401
    assert (await anonymous.get("/api/family/alerts")).status_code == 401
    assert (await anonymous.post(f"/api/family/alerts/{alert_id}/ack")).status_code == 401
    assert (await anonymous.get(f"/api/family/alerts/{alert_id}/snapshot")).status_code == 401
    assert (await anonymous.get("/api/danger-alerts")).status_code == 401
    # The family cookie is not the team's session.
    assert (await nadia.get("/api/danger-alerts")).status_code == 401

    assert (await team.post("/api/auth/login", json={"password": "pw-for-tests"})).status_code == 200
    items = (await team.get("/api/danger-alerts?limit=50")).json()["items"]
    assert [i["id"] for i in items] == [alert_id]
    assert items[0]["person"]["email"] == "georges@example.com" and items[0]["has_snapshot"] is True
    assert "acknowledged_by_me" not in items[0]
    other = await team.get(f"/api/danger-alerts?user_id={uuid.uuid4()}")
    assert other.json()["items"] == []
    snap = await team.get(f"/api/danger-alerts/{alert_id}/snapshot")
    assert snap.status_code == 200 and snap.content.startswith(b"\xff\xd8\xff")


# ---------------------------------------------------------------------- the 60 s rule
async def test_one_open_alert_per_kind_per_minute(
    new_client: Callable[[], httpx.AsyncClient], services: Any
) -> None:
    nadia = new_client()
    _, phone = await family_with_person(nadia, NADIA, GEORGES)

    first = await raise_alert(nadia, phone, trigger="voice")
    assert first.status_code == 201
    repeat = await raise_alert(nadia, phone, trigger="long_press")
    assert repeat.status_code == 200 and repeat.json() == first.json()
    # Two presses at the same moment still make one alert.
    together = await asyncio.gather(*(raise_alert(nadia, phone) for _ in range(3)))
    assert {r.json()["id"] for r in together} == {first.json()["id"]}
    # Another kind is another alert.
    assert (await raise_alert(nadia, phone, kind="fall")).status_code == 201
    assert await count_alerts(services) == 2

    # Once the first is older than 60 s, a new SOS is a new alert.
    async with services.db.session() as s:
        await s.execute(
            update(DangerAlert)
            .where(DangerAlert.id == uuid.UUID(first.json()["id"]))
            .values(created_at=datetime.now(UTC) - timedelta(seconds=61))
        )
    later = await raise_alert(nadia, phone)
    assert later.status_code == 201 and later.json()["id"] != first.json()["id"]

    # Only OPEN alerts count: after "I'm OK", a new SOS right away is a new alert.
    await nadia.post(f"/api/danger-alerts/{later.json()['id']}/cancel", headers=phone)
    assert (await raise_alert(nadia, phone)).status_code == 201
    assert await count_alerts(services) == 4


# ---------------------------------------------------------------------- input checks
async def test_the_snapshot_must_really_be_a_jpeg(
    new_client: Callable[[], httpx.AsyncClient], services: Any
) -> None:
    nadia = new_client()
    _, phone = await family_with_person(nadia, NADIA, GEORGES)
    bad = {
        "a png": b64(png()),
        "jpeg magic then junk": b64(b"\xff\xd8\xff\xe0" + b"\x00junk" * 50),
        "not base64": "this is not base64!!",
    }
    for case, snapshot in bad.items():
        r = await raise_alert(nadia, phone, snapshot_jpeg=snapshot)
        assert r.status_code == 422, case
    too_big = b"\xff\xd8\xff\xe0" + b"\x00" * (600 * 1024)
    assert (await raise_alert(nadia, phone, snapshot_jpeg=b64(too_big))).status_code == 413
    assert await count_alerts(services) == 0  # nothing stored for a refused alert

    # A data: URL is fine; an empty snapshot means none.
    r = await raise_alert(nadia, phone, snapshot_jpeg=f"data:image/jpeg;base64,{b64(_tiny_jpeg())}")
    assert r.status_code == 201
    r = await raise_alert(nadia, phone, kind="fall", snapshot_jpeg="")
    assert r.status_code == 201
    alerts = {a["kind"]: a for a in (await nadia.get("/api/family/alerts")).json()}
    assert alerts["sos"]["has_snapshot"] is True and alerts["fall"]["has_snapshot"] is False
    no_pic = await nadia.get(f"/api/family/alerts/{alerts['fall']['id']}/snapshot")
    assert no_pic.status_code == 404


async def test_latitude_and_longitude_come_together(
    new_client: Callable[[], httpx.AsyncClient], services: Any
) -> None:
    nadia = new_client()
    _, phone = await family_with_person(nadia, NADIA, GEORGES)
    for bad in (
        {"latitude": 33.9},
        {"longitude": 35.5},
        {"latitude": 91, "longitude": 35.5},
        {"latitude": 33.9, "longitude": -181},
        {"latitude": 33.9, "longitude": 35.5, "accuracy_m": -1},
    ):
        assert (await raise_alert(nadia, phone, **bad)).status_code == 422, bad
    assert await count_alerts(services) == 0

    assert (await raise_alert(nadia, phone)).status_code == 201
    a = (await nadia.get("/api/family/alerts")).json()[0]
    assert a["latitude"] is None and a["longitude"] is None and a["maps_url"] is None

    r = await raise_alert(nadia, phone, kind="fall", latitude=-33.5, longitude=-70.25)
    assert r.status_code == 201
    a = (await nadia.get("/api/family/alerts")).json()[0]
    assert a["maps_url"] == "https://maps.google.com/?q=-33.500000,-70.250000" and a["accuracy_m"] is None


async def test_kind_trigger_and_details_limits(
    new_client: Callable[[], httpx.AsyncClient], services: Any
) -> None:
    nadia = new_client()
    _, phone = await family_with_person(nadia, NADIA, GEORGES)
    assert (await raise_alert(nadia, phone, kind="door")).status_code == 422
    assert (await raise_alert(nadia, phone, trigger="x" * 33)).status_code == 422
    assert (await raise_alert(nadia, phone, details={"note": "x" * 4100})).status_code == 422
    assert (await raise_alert(nadia, phone, details=["not", "an", "object"])).status_code == 422
    assert await count_alerts(services) == 0
    # A field the server does not know is ignored, not refused: an SOS must get through.
    r = await raise_alert(nadia, phone, trigger="stairs_ahead", kind="camera_danger", app_version="2.0")
    assert r.status_code == 201


# ---------------------------------------------------------------------- live updates
async def test_the_dashboard_websocket_hears_each_change(
    app: FastAPI, new_client: Callable[[], httpx.AsyncClient]
) -> None:
    nadia = new_client()
    _, phone = await family_with_person(nadia, NADIA, GEORGES)
    queue = app.state.hub.subscribe()
    alert_id = (await raise_alert(nadia, phone)).json()["id"]
    await nadia.post(f"/api/family/alerts/{alert_id}/ack")
    await nadia.post(f"/api/danger-alerts/{alert_id}/cancel", headers=phone)

    seen: list[str] = []
    async with asyncio.timeout(5):
        while len(seen) < 3:
            event = await queue.get()
            if event["type"] == "danger_alert":
                assert event["alert"]["id"] == alert_id
                seen.append(event["alert"]["event"])
    assert seen == ["created", "acknowledged", "cancelled"]
    app.state.hub.unsubscribe(queue)


# ---------------------------------------------------------------------- storage and cleanup
async def test_snapshots_outlive_the_frame_sweep_and_go_after_7_days(
    new_client: Callable[[], httpx.AsyncClient], services: Any
) -> None:
    nadia = new_client()
    _, phone = await family_with_person(nadia, NADIA, GEORGES)
    old_id = (await raise_alert(nadia, phone, snapshot_jpeg=b64(_tiny_jpeg()))).json()["id"]
    new_id = (await raise_alert(nadia, phone, kind="fall", snapshot_jpeg=b64(_tiny_jpeg()))).json()["id"]
    async with services.db.session() as s:
        old = await s.get(DangerAlert, uuid.UUID(old_id))
        new = await s.get(DangerAlert, uuid.UUID(new_id))
        assert old is not None and new is not None
        old_key, new_key = old.snapshot_key, new.snapshot_key
        old.created_at = datetime.now(UTC) - timedelta(days=8)
    assert old_key and new_key

    # The frames' age sweep never removes danger snapshots, however old the files are.
    await services.images.delete_older_than(datetime.now(UTC) + timedelta(days=30))
    assert await services.images.get(old_key) is not None and await services.images.get(new_key) is not None

    job = RetentionJob(services.settings, services.db, services.images, services.vectors, services.bus)
    await job.run_once()
    assert await services.images.get(old_key) is None
    assert await services.images.get(new_key) is not None
    alerts = {a["id"]: a for a in (await nadia.get("/api/family/alerts")).json()}
    assert alerts[old_id]["has_snapshot"] is False  # the row stays, without its picture
    assert alerts[new_id]["has_snapshot"] is True
    assert (await nadia.get(f"/api/family/alerts/{old_id}/snapshot")).status_code == 404


async def test_deleting_the_account_deletes_its_alerts_and_snapshots(
    new_client: Callable[[], httpx.AsyncClient], services: Any
) -> None:
    nadia = new_client()
    _, phone = await family_with_person(nadia, NADIA, GEORGES)
    alert_id = (await raise_alert(nadia, phone, snapshot_jpeg=b64(_tiny_jpeg()))).json()["id"]
    async with services.db.session() as s:
        row = await s.get(DangerAlert, uuid.UUID(alert_id))
    assert row is not None and row.snapshot_key
    assert (await nadia.delete("/api/account", headers=phone)).status_code == 204
    assert await count_alerts(services) == 0
    assert await services.images.get(row.snapshot_key) is None
    assert (await nadia.get("/api/family/alerts")).json() == []


# ---------------------------------------------------------------------- the server's face guard
async def test_the_server_blurs_faces_in_the_snapshot_before_storing_it(
    new_client: Callable[[], httpx.AsyncClient], services: Any
) -> None:
    """Defence in depth, as for frames: the phone blurs faces, then the server's YuNet guard
    looks again. (YuNet takes the test set's dog for a face, which makes a real-detector test.)"""
    from pathlib import Path

    import cv2
    import numpy as np

    nadia = new_client()
    _, phone = await family_with_person(nadia, NADIA, GEORGES)
    picture = (Path(__file__).parent / "assets" / "proxy-08-ar-dog.jpg").read_bytes()
    sent = cv2.imdecode(np.frombuffer(picture, np.uint8), cv2.IMREAD_COLOR)
    (x, y, w, h) = services.ingest.faces.detect(sent)[0]

    alert_id = (await raise_alert(nadia, phone, snapshot_jpeg=b64(picture))).json()["id"]
    stored = (await nadia.get(f"/api/family/alerts/{alert_id}/snapshot")).content
    assert stored != picture
    kept = cv2.imdecode(np.frombuffer(stored, np.uint8), cv2.IMREAD_COLOR)
    face = (slice(y, y + h), slice(x, x + w))
    assert np.abs(kept[face].astype(int) - sent[face].astype(int)).mean() > 10  # the face is gone
    corner = (slice(0, 60), slice(870, 960))
    assert np.abs(kept[corner].astype(int) - sent[corner].astype(int)).mean() < 6  # the rest is not


async def test_without_a_working_face_guard_the_alert_is_kept_without_its_picture(
    new_client: Callable[[], httpx.AsyncClient], services: Any, monkeypatch: pytest.MonkeyPatch
) -> None:
    nadia = new_client()
    _, phone = await family_with_person(nadia, NADIA, GEORGES)

    def broken(_image: Any) -> Any:
        raise RuntimeError("YuNet crashed")

    monkeypatch.setattr(services.ingest.faces, "blur", broken)
    r = await raise_alert(nadia, phone, snapshot_jpeg=b64(_tiny_jpeg()))
    assert r.status_code == 201  # fail closed for the picture, never for the alert
    monkeypatch.setattr(services.ingest, "faces", None)  # a server without the guard at all
    r2 = await raise_alert(nadia, phone, kind="fall", snapshot_jpeg=b64(_tiny_jpeg()))
    assert r2.status_code == 201
    alerts = (await nadia.get("/api/family/alerts")).json()
    assert [a["has_snapshot"] for a in alerts] == [False, False]


def _jpeg_claiming(width: int, height: int) -> bytes:
    """A few hundred bytes of JPEG whose header says width x height: decoders allocate the full
    size (then fill what the data does not cover), so it costs width x height x 3 bytes to open."""
    import struct

    data = bytearray(_tiny_jpeg())
    sof = data.index(b"\xff\xc0")  # baseline frame header: length, precision, height, width
    struct.pack_into(">HH", data, sof + 5, height, width)
    return bytes(data)


async def test_a_snapshot_claiming_a_huge_size_is_never_decoded_in_full(
    new_client: Callable[[], httpx.AsyncClient], services: Any, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Any phone account could make the API allocate gigabytes per alert (30000 x 30000 x 3 bytes
    from a 300-byte upload, ten at a time) through the face guard's full-colour decode."""
    nadia = new_client()
    _, phone = await family_with_person(nadia, NADIA, GEORGES)
    seen: list[tuple[int, ...]] = []
    blur = services.ingest.faces.blur

    def spy(image: Any) -> Any:
        seen.append(image.shape)
        return blur(image)

    monkeypatch.setattr(services.ingest.faces, "blur", spy)
    huge = _jpeg_claiming(12000, 12000)
    assert len(huge) < 1000
    r = await raise_alert(nadia, phone, snapshot_jpeg=b64(huge))
    assert r.status_code == 201  # the alert matters more than its picture
    assert seen == []  # never decoded for the face guard
    assert [a["has_snapshot"] for a in (await nadia.get("/api/family/alerts")).json()] == [False]
