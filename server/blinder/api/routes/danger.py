"""Danger alerts (docs/API.md "Danger alerts").

The phone sends one when its person may be in danger: SOS, a fall, danger seen by the camera
(a vehicle approaching, stairs ahead), or not moving for a long time. The family members linked
to the person (care_links) see it on the website at once, with the snapshot and the phone's
location, and one of them presses "I'm on it". The person can cancel it ("I'm OK"). The team
dashboard lists them all. Not the `alerts` routes, which carry the phone's "Door ahead" warnings.
"""

from __future__ import annotations

import asyncio
import base64
import binascii
import io
import uuid
import warnings
from datetime import UTC, datetime, timedelta
from typing import Any

import cv2
import numpy as np
from fastapi import APIRouter, HTTPException, Query, Response, status
from PIL import Image
from sqlalchemy import Select, func, select
from sqlalchemy.orm import aliased

from blinder.accounts.service import AccountError
from blinder.api.deps import Admin, DeviceAuth, FamilyAuth, ServicesDep, rate_limit
from blinder.api.schemas import DANGER_SNAPSHOT_MAX_BYTES, DangerAlertBody
from blinder.api.serialize import iso
from blinder.api.services import Services
from blinder.bus import DANGER
from blinder.db.models import CareLink, DangerAlert, User
from blinder.logs import get_logger
from blinder.storage.images import danger_snapshot_key

router = APIRouter(prefix="/api")
log = get_logger(__name__)

# At most one open alert of the same kind per person in this window; a repeat returns the first.
DUPLICATE_WINDOW = timedelta(seconds=60)

_AckedBy = aliased(User)
SNAPSHOT_MAX_PIXELS = 4096 * 4096  # the phone sends one camera frame (1080p at most)


# ---------------------------------------------------------------------- helpers
def _decode_snapshot(value: str) -> bytes:
    """The phone's base64 JPEG, checked: at most 600 KB, and really a JPEG (it decodes)."""
    raw = value.strip()
    if raw.startswith("data:"):  # tolerate a data: URL
        raw = raw.partition(",")[2]
    try:
        data = base64.b64decode("".join(raw.split()), validate=True)
    except (binascii.Error, ValueError) as exc:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_CONTENT, "snapshot_jpeg is not base64") from exc
    if len(data) > DANGER_SNAPSHOT_MAX_BYTES:
        raise HTTPException(status.HTTP_413_CONTENT_TOO_LARGE, "snapshot larger than 600 KB")
    if not data.startswith(b"\xff\xd8\xff"):
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_CONTENT, "snapshot_jpeg must be a JPEG")
    image = cv2.imdecode(np.frombuffer(data, dtype=np.uint8), cv2.IMREAD_REDUCED_GRAYSCALE_8)
    if image is None:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_CONTENT, "snapshot_jpeg could not be decoded")
    return data


def _guard_faces(guard: Any, data: bytes) -> bytes | None:
    """The server's face guard on the snapshot, like on every kept frame (the phone already blurred
    it; this is the second pass). Unchanged bytes when no face is found, a re-encoded JPEG when one
    was blurred, None (no picture) when there is no guard on this server: fail closed.
    A picture whose header claims more than SNAPSHOT_MAX_PIXELS raises before anything is decoded
    (a 300-byte JPEG can claim 30000 x 30000: 2.7 GB to decode in full)."""
    if guard is None:
        return None
    with warnings.catch_warnings():
        warnings.simplefilter("ignore", Image.DecompressionBombWarning)
        with Image.open(io.BytesIO(data)) as header:  # reads the header only
            width, height = header.size
    if width * height > SNAPSHOT_MAX_PIXELS:
        raise ValueError(f"snapshot claims {width}x{height} pixels")
    image = cv2.imdecode(np.frombuffer(data, dtype=np.uint8), cv2.IMREAD_COLOR)
    if image is None:
        return None
    blurred, faces = guard.blur(image)
    if not faces:
        return data
    ok, buffer = cv2.imencode(".jpg", blurred, [cv2.IMWRITE_JPEG_QUALITY, 85])
    if not ok:
        raise RuntimeError("JPEG encoding failed")
    return bytes(buffer.tobytes())


def _maps_url(alert: DangerAlert) -> str | None:
    if alert.latitude is None or alert.longitude is None:
        return None
    return f"https://maps.google.com/?q={alert.latitude:.6f},{alert.longitude:.6f}"


def _alert_json(
    alert: DangerAlert,
    person: User,
    acked_by: User | None,
    *,
    viewer: uuid.UUID | None = None,
    with_email: bool = False,
) -> dict[str, Any]:
    who: dict[str, Any] = {"id": str(person.id), "name": person.name}
    if with_email:
        who["email"] = person.email
    out: dict[str, Any] = {
        "id": str(alert.id),
        "person": who,
        "kind": alert.kind,
        "trigger": alert.trigger,
        "details": alert.details or {},
        "created_at": iso(alert.created_at),
        "status": alert.status,
        "acknowledged_at": iso(alert.acknowledged_at),
        "acknowledged_by_name": acked_by.name if acked_by is not None else None,
        "cancelled_at": iso(alert.cancelled_at),
        "has_snapshot": alert.snapshot_key is not None,
        "latitude": alert.latitude,
        "longitude": alert.longitude,
        "accuracy_m": alert.location_accuracy_m,
        "maps_url": _maps_url(alert),
    }
    if viewer is not None:
        out["acknowledged_by_me"] = alert.acknowledged_by == viewer
    return out


def _created_json(alert: DangerAlert) -> dict[str, Any]:
    return {"id": str(alert.id), "status": alert.status, "created_at": iso(alert.created_at)}


def _with_people() -> Select[DangerAlert, User, User]:
    return (
        select(DangerAlert, User, _AckedBy)
        .join(User, User.id == DangerAlert.person_user_id)
        .outerjoin(_AckedBy, _AckedBy.id == DangerAlert.acknowledged_by)
    )


def _linked_to(family_id: uuid.UUID) -> Any:
    """Only the alerts of people this family member is linked to (care_links)."""
    return DangerAlert.person_user_id.in_(
        select(CareLink.person_user_id).where(CareLink.family_user_id == family_id)
    )


async def _family_member(services: Services, family_id: uuid.UUID) -> None:
    try:
        await services.family.get_family(family_id)
    except AccountError as exc:
        raise HTTPException(exc.status, exc.detail) from exc


async def _publish(services: Services, alert: DangerAlert, event: str) -> None:
    """Tell the dashboards (WebSocket `danger_alert`). The alert is already stored, so a bus
    problem must not fail the request: the pages poll as well."""
    try:
        await services.bus.publish(
            DANGER,
            {
                "event": event,
                "id": str(alert.id),
                "person_user_id": str(alert.person_user_id),
                "kind": alert.kind,
                "status": alert.status,
                "at": iso(datetime.now(UTC)),
            },
            key=str(alert.person_user_id),
        )
    except Exception:
        log.exception("danger.publish_failed", alert_id=str(alert.id), change=event)


# ---------------------------------------------------------------------- the phone
@router.post("/danger-alerts", status_code=status.HTTP_201_CREATED)
async def create_danger_alert(
    body: DangerAlertBody, who: DeviceAuth, response: Response, services: ServicesDep
) -> dict[str, Any]:
    rate_limit(services, "danger", str(who.device_id), per_minute=30, burst=10)
    assert who.user_id is not None
    snapshot = _decode_snapshot(body.snapshot_jpeg) if body.snapshot_jpeg else None
    if snapshot is not None:
        try:
            snapshot = await asyncio.to_thread(_guard_faces, services.ingest.faces, snapshot)
        except Exception:  # the alert matters more than its picture: keep it, without the picture
            log.exception("danger.snapshot_guard_failed", person_id=str(who.user_id))
            snapshot = None
        else:
            if snapshot is None:
                log.warning("danger.snapshot_dropped", person_id=str(who.user_id), reason="no face guard")
    now = datetime.now(UTC)
    async with services.db.session() as s:
        # One request at a time per (person, kind): two quick presses make one alert.
        await s.execute(
            select(func.pg_advisory_xact_lock(func.hashtext(f"danger:{who.user_id}:{body.kind}")))
        )
        existing = (
            await s.execute(
                select(DangerAlert)
                .where(
                    DangerAlert.person_user_id == who.user_id,
                    DangerAlert.kind == body.kind,
                    DangerAlert.status == "open",
                    DangerAlert.created_at > now - DUPLICATE_WINDOW,
                )
                .order_by(DangerAlert.created_at.desc())
                .limit(1)
            )
        ).scalar_one_or_none()
        if existing is not None:
            response.status_code = status.HTTP_200_OK
            return _created_json(existing)

        has_location = body.latitude is not None and body.longitude is not None
        alert = DangerAlert(
            id=uuid.uuid4(),
            person_user_id=who.user_id,
            device_id=who.device_id,
            kind=body.kind,
            trigger=body.trigger,
            details=body.details or {},
            latitude=body.latitude if has_location else None,
            longitude=body.longitude if has_location else None,
            location_accuracy_m=body.accuracy_m if has_location else None,
            status="open",
            created_at=now,
        )
        if snapshot is not None:
            key = danger_snapshot_key(who.user_id, alert.id)
            try:
                await services.images.put(key, snapshot)
                alert.snapshot_key = key
            except Exception:  # the alert matters more than its picture
                log.exception("danger.snapshot_store_failed", alert_id=str(alert.id))
        s.add(alert)
    log.info(
        "danger.created",
        alert_id=str(alert.id),
        person_id=str(who.user_id),
        kind=alert.kind,
        trigger=alert.trigger,
        snapshot=alert.snapshot_key is not None,
        location=has_location,
    )
    await _publish(services, alert, "created")
    return _created_json(alert)


@router.post("/danger-alerts/{alert_id}/cancel")
async def cancel_danger_alert(alert_id: uuid.UUID, who: DeviceAuth, services: ServicesDep) -> dict[str, Any]:
    """The person says "I'm OK". Works on an acknowledged alert too (the family then sees it
    cancelled); cancelling twice changes nothing."""
    rate_limit(services, "danger-cancel", str(who.device_id), per_minute=60, burst=20)
    async with services.db.session() as s:
        alert = (
            await s.execute(
                select(DangerAlert)
                .where(DangerAlert.id == alert_id, DangerAlert.person_user_id == who.user_id)
                .with_for_update()
            )
        ).scalar_one_or_none()
        if alert is None:
            raise HTTPException(status.HTTP_404_NOT_FOUND, "no such alert")
        changed = alert.status != "cancelled"
        if changed:
            alert.status = "cancelled"
            alert.cancelled_at = datetime.now(UTC)
    if changed:
        log.info("danger.cancelled", alert_id=str(alert.id), person_id=str(who.user_id))
        await _publish(services, alert, "cancelled")
    return {"id": str(alert.id), "status": alert.status}


# ---------------------------------------------------------------------- the family website
@router.get("/family/alerts")
async def family_alerts(
    who: FamilyAuth, services: ServicesDep, limit: int = Query(20, ge=1, le=100)
) -> list[dict[str, Any]]:
    """The alerts of the people this family member is linked to, newest first."""
    await _family_member(services, who)
    async with services.db.session() as s:
        rows = (
            await s.execute(
                _with_people().where(_linked_to(who)).order_by(DangerAlert.created_at.desc()).limit(limit)
            )
        ).all()
    return [_alert_json(alert, person, acked, viewer=who) for alert, person, acked in rows]


@router.get("/family/alerts/{alert_id}/snapshot")
async def family_alert_snapshot(alert_id: uuid.UUID, who: FamilyAuth, services: ServicesDep) -> Response:
    await _family_member(services, who)
    async with services.db.session() as s:
        key = (
            await s.execute(
                select(DangerAlert.snapshot_key).where(DangerAlert.id == alert_id, _linked_to(who))
            )
        ).scalar_one_or_none()
    data = await services.images.get(key) if key else None
    if data is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "no snapshot")
    return Response(data, media_type="image/jpeg", headers={"Cache-Control": "private, max-age=300"})


@router.post("/family/alerts/{alert_id}/ack")
async def family_alert_ack(alert_id: uuid.UUID, who: FamilyAuth, services: ServicesDep) -> dict[str, Any]:
    """The family member says "I'm on it". Only an open alert changes: a cancelled one stays
    cancelled, and an alert someone else already took keeps their name. Returns the alert now."""
    await _family_member(services, who)
    async with services.db.session() as s:
        alert = (
            await s.execute(
                select(DangerAlert).where(DangerAlert.id == alert_id, _linked_to(who)).with_for_update()
            )
        ).scalar_one_or_none()
        if alert is None:
            raise HTTPException(status.HTTP_404_NOT_FOUND, "no such alert")
        changed = alert.status == "open"
        if changed:
            alert.status = "acknowledged"
            alert.acknowledged_at = datetime.now(UTC)
            alert.acknowledged_by = who
    if changed:
        log.info("danger.acknowledged", alert_id=str(alert.id), family_id=str(who))
        await _publish(services, alert, "acknowledged")
    async with services.db.session() as s:
        row = (await s.execute(_with_people().where(DangerAlert.id == alert_id))).one()
    return _alert_json(row[0], row[1], row[2], viewer=who)


# ---------------------------------------------------------------------- the team dashboard
@router.get("/danger-alerts")
async def list_danger_alerts(
    _: Admin,
    services: ServicesDep,
    limit: int = Query(50, ge=1, le=200),
    user_id: uuid.UUID | None = None,
) -> dict[str, Any]:
    stmt = _with_people().order_by(DangerAlert.created_at.desc()).limit(limit)
    if user_id is not None:
        stmt = stmt.where(DangerAlert.person_user_id == user_id)
    async with services.db.session() as s:
        rows = (await s.execute(stmt)).all()
    return {"items": [_alert_json(a, p, k, with_email=True) for a, p, k in rows]}


@router.get("/danger-alerts/{alert_id}/snapshot")
async def danger_alert_snapshot(alert_id: uuid.UUID, _: Admin, services: ServicesDep) -> Response:
    async with services.db.session() as s:
        key = (
            await s.execute(select(DangerAlert.snapshot_key).where(DangerAlert.id == alert_id))
        ).scalar_one_or_none()
    data = await services.images.get(key) if key else None
    if data is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "no snapshot")
    return Response(data, media_type="image/jpeg", headers={"Cache-Control": "private, max-age=300"})
