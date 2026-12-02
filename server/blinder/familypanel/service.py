"""The family panel's database work: the phone's status and location reports, the notifications
they cause (phone offline / back, low battery, left / arrived), and the scheduled checks.

Every notification is written once:
- `phone_offline`: a phone that was in use (camera on or streaming) has not reported for
  OFFLINE_AFTER. `device_status.offline_alerted_at` is set in the same UPDATE that finds it, so two
  processes never write it twice; `phone_back` when that phone reports again (and the mark is
  cleared).
- `low_battery`: at most LOW_BATTERY (15 %) and unplugged, once per discharge: the notification
  remembers its device, and a later charging/full report marks it `recharged`; only then can the
  next one be written.
- `left_place` / `arrived_place`: once per crossing (geofence.py; the place keeps `is_inside`).
"""

from __future__ import annotations

import uuid
from collections.abc import Sequence
from dataclasses import dataclass
from datetime import datetime, timedelta
from typing import Any

from sqlalchemy import and_, delete, func, or_, select, update
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession

from blinder.db.models import (
    DailySummary,
    Device,
    DeviceStatus,
    FamilyMessage,
    FamilyNotification,
    FamilyPlace,
    PersonLocation,
)
from blinder.db.session import Database
from blinder.familypanel.geofence import Fix, classify, replay
from blinder.logs import get_logger

log = get_logger(__name__)

OFFLINE_AFTER = timedelta(minutes=10)
OFFLINE_LOOKBACK = timedelta(hours=6)  # older silences are not announced (e.g. after a long server stop)
ONLINE_WITHIN = timedelta(minutes=3)  # the website's "online" dot
LOW_BATTERY = 0.15
LOCATION_KEEP = timedelta(hours=48)
NOTIFICATION_KEEP = timedelta(days=30)
MESSAGE_KEEP = timedelta(days=30)
SUMMARY_KEEP_DAYS = 30
FUTURE_SLACK = timedelta(minutes=2)  # a phone clock a little ahead is fine; further is clamped
REPLAY_FIXES = 40  # the geofence looks at most at this many recent fixes per request
LEARN_FROM = timedelta(minutes=10)  # a new place learns its state from a fix at most this old

KINDS = ("left_place", "arrived_place", "phone_offline", "phone_back", "low_battery")


@dataclass(frozen=True)
class StatusReport:
    battery_level: float | None
    battery_state: str | None
    camera_on: bool
    streaming: bool
    thermal: str | None
    network: str | None
    app_version: str | None


def notification(
    person_id: uuid.UUID,
    kind: str,
    now: datetime,
    *,
    place: FamilyPlace | None = None,
    details: dict[str, Any] | None = None,
) -> FamilyNotification:
    assert kind in KINDS
    return FamilyNotification(
        id=uuid.uuid4(),
        person_user_id=person_id,
        kind=kind,
        place_id=place.id if place is not None else None,
        place_name=place.name if place is not None else None,
        details=details or {},
        created_at=now,
    )


# ---------------------------------------------------------------------- phone status
async def record_status(
    db: Database, device_id: uuid.UUID, person_id: uuid.UUID, report: StatusReport, now: datetime
) -> list[str]:
    """Store the phone's status (one row per phone) and write phone_back / low_battery when due.
    Returns the kinds of the notifications written."""
    written: list[FamilyNotification] = []
    async with db.session() as s:
        previous = (
            await s.execute(select(DeviceStatus).where(DeviceStatus.device_id == device_id).with_for_update())
        ).scalar_one_or_none()
        device_name = (
            await s.execute(select(Device.name).where(Device.id == device_id))
        ).scalar_one_or_none()

        if previous is not None and previous.offline_alerted_at is not None:
            minutes = max(0, round((now - previous.reported_at).total_seconds() / 60))
            written.append(
                notification(
                    person_id,
                    "phone_back",
                    now,
                    details={
                        "device_id": str(device_id),
                        "device_name": device_name,
                        "offline_minutes": minutes,
                    },
                )
            )

        if report.battery_state in ("charging", "full"):
            await _mark_recharged(s, person_id, device_id)
        elif await _low_battery_due(s, person_id, device_id, report):
            written.append(
                notification(
                    person_id,
                    "low_battery",
                    now,
                    details={
                        "device_id": str(device_id),
                        "device_name": device_name,
                        "battery_level": report.battery_level,
                    },
                )
            )

        values = {
            "user_id": person_id,
            "battery_level": report.battery_level,
            "battery_state": report.battery_state,
            "camera_on": report.camera_on,
            "streaming": report.streaming,
            "thermal": report.thermal,
            "network": report.network,
            "app_version": report.app_version,
            "reported_at": now,
            "offline_alerted_at": None,
        }
        await s.execute(
            pg_insert(DeviceStatus)
            .values(device_id=device_id, **values)
            .on_conflict_do_update(index_elements=[DeviceStatus.device_id], set_=values)
        )
        s.add_all(written)
    for n in written:
        log.info("family_panel.notification", kind=n.kind, person_id=str(person_id), device_id=str(device_id))
    return [n.kind for n in written]


def _low_battery_filter(person_id: uuid.UUID, device_id: uuid.UUID) -> Any:
    return and_(
        FamilyNotification.person_user_id == person_id,
        FamilyNotification.kind == "low_battery",
        FamilyNotification.details["device_id"].astext == str(device_id),
    )


async def _mark_recharged(s: AsyncSession, person_id: uuid.UUID, device_id: uuid.UUID) -> None:
    await s.execute(
        update(FamilyNotification)
        .where(
            _low_battery_filter(person_id, device_id),
            ~FamilyNotification.details.has_key("recharged"),
        )
        .values(details=FamilyNotification.details.op("||")(func.jsonb_build_object("recharged", True)))
    )


async def _low_battery_due(
    s: AsyncSession, person_id: uuid.UUID, device_id: uuid.UUID, report: StatusReport
) -> bool:
    if report.battery_state != "unplugged" or report.battery_level is None:
        return False
    if report.battery_level > LOW_BATTERY:
        return False
    last = (
        await s.execute(
            select(FamilyNotification.details)
            .where(_low_battery_filter(person_id, device_id))
            .order_by(FamilyNotification.created_at.desc())
            .limit(1)
        )
    ).scalar_one_or_none()
    return last is None or bool(last.get("recharged"))


async def check_offline(db: Database, now: datetime) -> int:
    """Write `phone_offline` for every phone in use that went quiet. Returns how many."""
    async with db.session() as s:
        rows = (
            await s.execute(
                update(DeviceStatus)
                .where(
                    DeviceStatus.offline_alerted_at.is_(None),
                    or_(DeviceStatus.camera_on.is_(True), DeviceStatus.streaming.is_(True)),
                    DeviceStatus.reported_at < now - OFFLINE_AFTER,
                    DeviceStatus.reported_at > now - OFFLINE_LOOKBACK,
                )
                .values(offline_alerted_at=now)
                .returning(DeviceStatus.device_id, DeviceStatus.user_id, DeviceStatus.reported_at)
            )
        ).all()
        if not rows:
            return 0
        names = dict(
            (await s.execute(select(Device.id, Device.name).where(Device.id.in_([r[0] for r in rows])))).all()
        )
        for device_id, person_id, reported_at in rows:
            s.add(
                notification(
                    person_id,
                    "phone_offline",
                    now,
                    details={
                        "device_id": str(device_id),
                        "device_name": names.get(device_id),
                        "last_seen_at": reported_at.isoformat(),
                    },
                )
            )
    log.info("family_panel.phones_offline", count=len(rows))
    return len(rows)


# ---------------------------------------------------------------------- locations and places
async def record_locations(
    db: Database, person_id: uuid.UUID, device_id: uuid.UUID | None, fixes: Sequence[Fix], now: datetime
) -> list[str]:
    """Store the fixes (oldest first; older than 48 h dropped, future times clamped) and run every
    place of the person through the geofence. Returns the kinds of the notifications written."""
    kept = [
        Fix(f.latitude, f.longitude, f.accuracy_m, min(f.recorded_at, now))
        if f.recorded_at > now + FUTURE_SLACK
        else f
        for f in fixes
        if f.recorded_at > now - LOCATION_KEEP
    ]
    if not kept:
        return []
    written: list[FamilyNotification] = []
    async with db.session() as s:
        s.add_all(
            PersonLocation(
                person_user_id=person_id,
                device_id=device_id,
                latitude=f.latitude,
                longitude=f.longitude,
                accuracy_m=f.accuracy_m,
                recorded_at=f.recorded_at,
                received_at=now,
            )
            for f in kept
        )
        await s.flush()
        places = (
            (
                await s.execute(
                    select(FamilyPlace)
                    .where(FamilyPlace.person_user_id == person_id)
                    .order_by(FamilyPlace.created_at)
                    .with_for_update()
                )
            )
            .scalars()
            .all()
        )
        if places:
            recent = await _recent_fixes(s, person_id, now)
            for place in places:
                written.extend(_advance_place(place, recent, now))
        s.add_all(written)
    for n in written:
        log.info("family_panel.notification", kind=n.kind, person_id=str(person_id), place=n.place_name)
    return [n.kind for n in written]


async def _recent_fixes(s: AsyncSession, person_id: uuid.UUID, now: datetime) -> list[Fix]:
    rows = (
        await s.execute(
            select(
                PersonLocation.latitude,
                PersonLocation.longitude,
                PersonLocation.accuracy_m,
                PersonLocation.recorded_at,
            )
            .where(
                PersonLocation.person_user_id == person_id, PersonLocation.recorded_at > now - LOCATION_KEEP
            )
            .order_by(PersonLocation.recorded_at.desc(), PersonLocation.id.desc())
            .limit(REPLAY_FIXES)
        )
    ).all()
    return [Fix(lat, lon, acc, at) for lat, lon, acc, at in reversed(rows)]


def _advance_place(place: FamilyPlace, recent: Sequence[Fix], now: datetime) -> list[FamilyNotification]:
    """Apply the fixes since the place last changed; return the notifications to write."""
    since = place.state_changed_at or (place.created_at - LEARN_FROM)
    fixes = [f for f in recent if f.recorded_at > since]
    crossings = replay(place.is_inside, fixes, place.latitude, place.longitude, place.radius_m)
    out: list[FamilyNotification] = []
    for c in crossings:
        place.is_inside = c.inside
        place.state_changed_at = c.at
        if c.initial:
            continue
        if (c.inside and not place.notify_arrive) or (not c.inside and not place.notify_leave):
            continue
        out.append(
            notification(
                place.person_user_id,
                "arrived_place" if c.inside else "left_place",
                now,
                place=place,
                details={
                    "place_kind": place.kind,
                    "recorded_at": c.at.isoformat(),
                    "latitude": round(c.fix.latitude, 6),
                    "longitude": round(c.fix.longitude, 6),
                    "accuracy_m": c.fix.accuracy_m,
                },
            )
        )
    return out


async def learn_place_state(s: AsyncSession, place: FamilyPlace, now: datetime) -> None:
    """A new (or moved) place takes its state from the latest recent fix, silently, so the next
    crossing is the first alert. Without a clear recent fix it stays unknown, and only fixes from
    now on count (older ones never announce anything about a place drawn after them)."""
    place.is_inside = None
    place.state_changed_at = now
    latest = (
        await s.execute(
            select(
                PersonLocation.latitude,
                PersonLocation.longitude,
                PersonLocation.accuracy_m,
                PersonLocation.recorded_at,
            )
            .where(
                PersonLocation.person_user_id == place.person_user_id,
                PersonLocation.recorded_at > now - LEARN_FROM,
            )
            .order_by(PersonLocation.recorded_at.desc())
            .limit(1)
        )
    ).first()
    if latest is None:
        return
    fix = Fix(*latest)
    side = classify(fix, place.latitude, place.longitude, place.radius_m)
    if side.value != "unsure":
        place.is_inside = side.value == "inside"
        place.state_changed_at = fix.recorded_at


# ---------------------------------------------------------------------- retention
async def delete_old_rows(db: Database, now: datetime) -> dict[str, int]:
    """Locations after 48 h; notifications, messages and daily summaries after 30 days."""
    sweeps: dict[str, Any] = {
        "locations": delete(PersonLocation).where(PersonLocation.recorded_at < now - LOCATION_KEEP),
        "notifications": delete(FamilyNotification).where(
            FamilyNotification.created_at < now - NOTIFICATION_KEEP
        ),
        "messages": delete(FamilyMessage).where(FamilyMessage.created_at < now - MESSAGE_KEEP),
        "summaries": delete(DailySummary).where(
            DailySummary.day < (now - timedelta(days=SUMMARY_KEEP_DAYS)).date()
        ),
    }
    counts: dict[str, int] = {}
    async with db.session() as s:
        for name, statement in sweeps.items():
            result: Any = await s.execute(statement)
            counts[name] = int(result.rowcount or 0)
    if any(counts.values()):
        log.info("cleanup.family_panel", **counts)
    return counts
