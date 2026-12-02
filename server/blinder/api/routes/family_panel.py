"""The family website's panel for each person they look after (docs/API.md "Family panel").

The phone's status, where the person is (today's trail) and the family's places with left /
arrived alerts, messages to the person (spoken by the phone) and their voice replies, the daily
summary, and the calm notifications list. Session: the `blinder_family` cookie. Every query is
scoped to the people linked to the signed-in family member (care_links): anyone else is 404,
whether or not they exist.
"""

from __future__ import annotations

import re
import uuid
from datetime import UTC, date, datetime, timedelta
from typing import Any, Literal

from fastapi import APIRouter, HTTPException, Query, Response, status
from pydantic import BaseModel, ConfigDict, Field, field_validator
from sqlalchemy import func, select, update
from sqlalchemy.orm import aliased

from blinder.accounts.service import AccountError
from blinder.api.deps import FamilyAuth, ServicesDep, rate_limit
from blinder.api.serialize import iso
from blinder.api.services import Services
from blinder.db.models import (
    CareLink,
    DailySummary,
    Device,
    DeviceStatus,
    FamilyMessage,
    FamilyNotification,
    FamilyPlace,
    PersonLocation,
    PersonProfile,
    User,
)
from blinder.familypanel.service import LOCATION_KEEP, ONLINE_WITHIN, learn_place_state
from blinder.familypanel.summary import FAMILY_TIMEZONE, LANGUAGES, family_zone, today, write_summary
from blinder.logs import get_logger

router = APIRouter(prefix="/api/family")
log = get_logger(__name__)

MAX_PLACES = 30
MAX_POINTS = 3000
SUMMARY_DAYS = 7
_ARABIC = re.compile(r"[؀-ۿ]")
PlaceKind = Literal["home", "work", "school", "health", "shop", "other"]
_Sender = aliased(User)


# ---------------------------------------------------------------------- bodies
class _Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


def _clean_name(value: str | None) -> str | None:
    if value is None:
        return None
    value = " ".join(value.split())
    if not value:
        raise ValueError("name is empty")
    return value


class PlaceBody(_Strict):
    name: str = Field(min_length=1, max_length=80)
    kind: PlaceKind = "other"
    latitude: float = Field(ge=-90, le=90)
    longitude: float = Field(ge=-180, le=180)
    radius_m: float = Field(default=150, ge=30, le=2000)
    notify_leave: bool = True
    notify_arrive: bool = True

    _name = field_validator("name")(_clean_name)


class PlacePatchBody(_Strict):
    name: str | None = Field(default=None, min_length=1, max_length=80)
    kind: PlaceKind | None = None
    latitude: float | None = Field(default=None, ge=-90, le=90)
    longitude: float | None = Field(default=None, ge=-180, le=180)
    radius_m: float | None = Field(default=None, ge=30, le=2000)
    notify_leave: bool | None = None
    notify_arrive: bool | None = None

    _name = field_validator("name")(_clean_name)


class MessageBody(_Strict):
    text: str = Field(min_length=1, max_length=500)
    language: Literal["en", "fr", "ar"] | None = None

    @field_validator("text")
    @classmethod
    def _not_blank(cls, value: str) -> str:
        value = value.strip()
        if not value:
            raise ValueError("text is empty")
        return value


class SummaryBody(_Strict):
    language: Literal["en", "fr", "ar"] | None = None


# ---------------------------------------------------------------------- scope
async def _family(services: Services, who: uuid.UUID) -> None:
    try:
        await services.family.get_family(who)
    except AccountError as exc:
        raise HTTPException(exc.status, exc.detail) from exc


async def _linked(services: Services, who: uuid.UUID, person_id: uuid.UUID) -> User:
    """The person, if linked to this family member (401 signed out or not a family account,
    404 for anyone else)."""
    await _family(services, who)
    async with services.db.session() as s:
        person = (
            await s.execute(
                select(User)
                .join(CareLink, CareLink.person_user_id == User.id)
                .where(CareLink.family_user_id == who, CareLink.person_user_id == person_id)
            )
        ).scalar_one_or_none()
    if person is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "no such person")
    return person


def _round(value: float | None, digits: int) -> float | None:
    """REAL columns come back as 0.6200000047683716: send what the phone sent."""
    return None if value is None else round(value, digits)


def _linked_people(who: uuid.UUID) -> Any:
    return select(CareLink.person_user_id).where(CareLink.family_user_id == who)


# ---------------------------------------------------------------------- phone status
@router.get("/people/{person_id}/status")
async def person_status(person_id: uuid.UUID, who: FamilyAuth, services: ServicesDep) -> dict[str, Any]:
    await _linked(services, who, person_id)
    now = datetime.now(UTC)
    async with services.db.session() as s:
        rows = (
            await s.execute(
                select(DeviceStatus, Device.name)
                .join(Device, Device.id == DeviceStatus.device_id)
                .where(DeviceStatus.user_id == person_id, Device.revoked_at.is_(None))
                .order_by(DeviceStatus.reported_at.desc())
            )
        ).all()
    return {
        "devices": [
            {
                "device_id": str(st.device_id),
                "device_name": name,
                "battery_level": _round(st.battery_level, 3),
                "battery_state": st.battery_state,
                "camera_on": st.camera_on,
                "streaming": st.streaming,
                "thermal": st.thermal,
                "network": st.network,
                "app_version": st.app_version,
                "reported_at": iso(st.reported_at),
                "online": now - st.reported_at <= ONLINE_WITHIN,
            }
            for st, name in rows
        ]
    }


# ---------------------------------------------------------------------- location
def _point(row: Any) -> dict[str, Any]:
    return {
        "latitude": row.latitude,
        "longitude": row.longitude,
        "accuracy_m": _round(row.accuracy_m, 1),
        "recorded_at": iso(row.recorded_at),
    }


@router.get("/people/{person_id}/locations")
async def person_locations(
    person_id: uuid.UUID, who: FamilyAuth, services: ServicesDep, since: datetime | None = None
) -> dict[str, Any]:
    """The latest fix and the trail since `since` (default: the start of today, family time;
    never more than 48 hours back), oldest first, thinned to MAX_POINTS."""
    await _linked(services, who, person_id)
    now = datetime.now(UTC)
    floor = now - LOCATION_KEEP
    if since is None:
        since = datetime.combine(today(now), datetime.min.time(), family_zone())
    elif since.tzinfo is None:
        since = since.replace(tzinfo=UTC)
    since = max(since, floor)
    columns = (
        PersonLocation.latitude,
        PersonLocation.longitude,
        PersonLocation.accuracy_m,
        PersonLocation.recorded_at,
    )
    async with services.db.session() as s:
        latest = (
            await s.execute(
                select(*columns)
                .where(PersonLocation.person_user_id == person_id, PersonLocation.recorded_at > floor)
                .order_by(PersonLocation.recorded_at.desc())
                .limit(1)
            )
        ).first()
        rows = (
            await s.execute(
                select(*columns)
                .where(PersonLocation.person_user_id == person_id, PersonLocation.recorded_at >= since)
                .order_by(PersonLocation.recorded_at)
            )
        ).all()
    if len(rows) > MAX_POINTS:
        step = len(rows) / MAX_POINTS
        rows = [rows[int(i * step)] for i in range(MAX_POINTS - 1)] + [rows[-1]]
    return {"latest": _point(latest) if latest is not None else None, "points": [_point(r) for r in rows]}


# ---------------------------------------------------------------------- places
def _place(p: FamilyPlace) -> dict[str, Any]:
    return {
        "id": str(p.id),
        "name": p.name,
        "kind": p.kind,
        "latitude": p.latitude,
        "longitude": p.longitude,
        "radius_m": _round(p.radius_m, 1),
        "notify_leave": p.notify_leave,
        "notify_arrive": p.notify_arrive,
        "is_inside": p.is_inside,
        "state_changed_at": iso(p.state_changed_at),
        "created_at": iso(p.created_at),
    }


@router.get("/people/{person_id}/places")
async def list_places(person_id: uuid.UUID, who: FamilyAuth, services: ServicesDep) -> dict[str, Any]:
    await _linked(services, who, person_id)
    async with services.db.session() as s:
        places = (
            (
                await s.execute(
                    select(FamilyPlace)
                    .where(FamilyPlace.person_user_id == person_id)
                    .order_by(FamilyPlace.created_at)
                )
            )
            .scalars()
            .all()
        )
    return {"places": [_place(p) for p in places]}


@router.post("/people/{person_id}/places", status_code=status.HTTP_201_CREATED)
async def add_place(
    person_id: uuid.UUID, body: PlaceBody, who: FamilyAuth, services: ServicesDep
) -> dict[str, Any]:
    await _linked(services, who, person_id)
    rate_limit(services, "family-place", str(who), per_minute=30, burst=10)
    now = datetime.now(UTC)
    async with services.db.session() as s:
        # One request at a time per person, so the 30-place limit holds.
        await s.execute(select(func.pg_advisory_xact_lock(func.hashtext(f"places:{person_id}"))))
        count = (
            await s.execute(select(func.count()).where(FamilyPlace.person_user_id == person_id))
        ).scalar_one()
        if count >= MAX_PLACES:
            raise HTTPException(status.HTTP_409_CONFLICT, f"at most {MAX_PLACES} places per person")
        place = FamilyPlace(
            id=uuid.uuid4(),
            person_user_id=person_id,
            created_by=who,
            created_at=now,
            **body.model_dump(),
        )
        await learn_place_state(s, place, now)
        s.add(place)
    log.info("family_panel.place_added", family_id=str(who), person_id=str(person_id), kind=place.kind)
    return _place(place)


async def _own_place(s: Any, person_id: uuid.UUID, place_id: uuid.UUID) -> FamilyPlace:
    place = (
        await s.execute(
            select(FamilyPlace)
            .where(FamilyPlace.id == place_id, FamilyPlace.person_user_id == person_id)
            .with_for_update()
        )
    ).scalar_one_or_none()
    if place is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "no such place")
    return place


@router.patch("/people/{person_id}/places/{place_id}")
async def edit_place(
    person_id: uuid.UUID, place_id: uuid.UUID, body: PlacePatchBody, who: FamilyAuth, services: ServicesDep
) -> dict[str, Any]:
    """Change any field. Moving the place or changing its radius makes it learn its state again
    (silently, from the latest fix), so an edit never sends "left" or "arrived"."""
    await _linked(services, who, person_id)
    rate_limit(services, "family-place", str(who), per_minute=30, burst=10)
    changes = body.model_dump(exclude_unset=True, exclude_none=True)
    async with services.db.session() as s:
        place = await _own_place(s, person_id, place_id)
        moved = any(
            key in changes and changes[key] != getattr(place, key)
            for key in ("latitude", "longitude", "radius_m")
        )
        for key, value in changes.items():
            setattr(place, key, value)
        if moved:
            await learn_place_state(s, place, datetime.now(UTC))
    return _place(place)


@router.delete("/people/{person_id}/places/{place_id}", status_code=status.HTTP_204_NO_CONTENT)
async def delete_place(
    person_id: uuid.UUID, place_id: uuid.UUID, who: FamilyAuth, services: ServicesDep
) -> Response:
    await _linked(services, who, person_id)
    async with services.db.session() as s:
        place = await _own_place(s, person_id, place_id)
        await s.delete(place)
    return Response(status_code=status.HTTP_204_NO_CONTENT)


# ---------------------------------------------------------------------- messages
def _message(m: FamilyMessage, sender_name: str | None, viewer: uuid.UUID) -> dict[str, Any]:
    return {
        "id": str(m.id),
        "direction": m.direction,
        "text": m.text,
        "language": m.language,
        "created_at": iso(m.created_at),
        "delivered_at": iso(m.delivered_at),
        "spoken_at": iso(m.spoken_at),
        "read_at": iso(m.read_at),
        "sender_name": sender_name,
        "mine": m.sender_user_id == viewer,
    }


@router.get("/people/{person_id}/messages")
async def list_messages(
    person_id: uuid.UUID,
    who: FamilyAuth,
    services: ServicesDep,
    limit: int = Query(50, ge=1, le=200),
) -> dict[str, Any]:
    """The conversation with the person, oldest first (the last `limit` messages)."""
    await _linked(services, who, person_id)
    async with services.db.session() as s:
        rows = (
            await s.execute(
                select(FamilyMessage, _Sender.name)
                .outerjoin(_Sender, _Sender.id == FamilyMessage.sender_user_id)
                .where(FamilyMessage.person_user_id == person_id)
                .order_by(FamilyMessage.created_at.desc())
                .limit(limit)
            )
        ).all()
    return {"messages": [_message(m, name, who) for m, name in reversed(rows)]}


async def _message_language(services: Services, person_id: uuid.UUID, text: str, asked: str | None) -> str:
    if asked:
        return asked
    if _ARABIC.search(text):
        return "ar"
    async with services.db.session() as s:
        profile = await s.get(PersonProfile, person_id)
    languages = [x for x in (profile.languages if profile else []) or [] if x in LANGUAGES and x != "ar"]
    return languages[0] if languages else "en"


@router.post("/people/{person_id}/messages", status_code=status.HTTP_201_CREATED)
async def send_message(
    person_id: uuid.UUID, body: MessageBody, who: FamilyAuth, services: ServicesDep
) -> dict[str, Any]:
    """A message for the person: their phone fetches it (GET /api/device/messages) and says it."""
    await _linked(services, who, person_id)
    rate_limit(services, "family-message", str(who), per_minute=20, burst=5)
    message = FamilyMessage(
        id=uuid.uuid4(),
        person_user_id=person_id,
        sender_user_id=who,
        direction="to_person",
        text=body.text,
        language=await _message_language(services, person_id, body.text, body.language),
        created_at=datetime.now(UTC),
    )
    async with services.db.session() as s:
        s.add(message)
        sender = await s.get(User, who)
    log.info("family_panel.message_sent", family_id=str(who), person_id=str(person_id), chars=len(body.text))
    return _message(message, sender.name if sender else None, who)


@router.post("/people/{person_id}/messages/read")
async def read_messages(person_id: uuid.UUID, who: FamilyAuth, services: ServicesDep) -> dict[str, int]:
    """The family saw the person's replies: every unread one gets `read_at`."""
    await _linked(services, who, person_id)
    async with services.db.session() as s:
        marked = (
            await s.execute(
                update(FamilyMessage)
                .where(
                    FamilyMessage.person_user_id == person_id,
                    FamilyMessage.direction == "from_person",
                    FamilyMessage.read_at.is_(None),
                )
                .values(read_at=datetime.now(UTC))
                .returning(FamilyMessage.id)
            )
        ).all()
    return {"marked": len(marked)}


# ---------------------------------------------------------------------- daily summary
def _summary(d: DailySummary) -> dict[str, Any]:
    return {
        "day": d.day.isoformat(),
        "summary": d.summary,
        "stats": d.stats or {},
        "language": d.language,
        "model": d.model,
        "generated_at": iso(d.generated_at),
    }


@router.get("/people/{person_id}/summaries")
async def list_summaries(person_id: uuid.UUID, who: FamilyAuth, services: ServicesDep) -> dict[str, Any]:
    await _linked(services, who, person_id)
    day = today(datetime.now(UTC))
    async with services.db.session() as s:
        rows = (
            (
                await s.execute(
                    select(DailySummary)
                    .where(
                        DailySummary.person_user_id == person_id,
                        DailySummary.day > day - timedelta(days=SUMMARY_DAYS),
                    )
                    .order_by(DailySummary.day.desc())
                )
            )
            .scalars()
            .all()
        )
    return {"today": day.isoformat(), "timezone": FAMILY_TIMEZONE, "summaries": [_summary(r) for r in rows]}


@router.post("/people/{person_id}/summaries")
async def make_summary(
    person_id: uuid.UUID, who: FamilyAuth, services: ServicesDep, body: SummaryBody | None = None
) -> dict[str, Any]:
    """Write today's summary now (again if there is one). Claude takes a few seconds."""
    await _linked(services, who, person_id)
    rate_limit(services, "family-summary", f"{who}:{person_id}", per_minute=2, burst=3)
    now = datetime.now(UTC)
    day: date = today(now)
    summary = await write_summary(
        services.db,
        services.llm,
        services.settings.claude_model_main,
        person_id,
        day,
        body.language if body else None,
        now,
    )
    return _summary(summary)


# ---------------------------------------------------------------------- notifications
@router.get("/notifications")
async def list_notifications(
    who: FamilyAuth, services: ServicesDep, limit: int = Query(30, ge=1, le=100)
) -> list[dict[str, Any]]:
    """Left / arrived / phone offline / phone back / low battery, for every linked person,
    newest first."""
    await _family(services, who)
    async with services.db.session() as s:
        rows = (
            await s.execute(
                select(FamilyNotification, User.id, User.name)
                .join(User, User.id == FamilyNotification.person_user_id)
                .where(FamilyNotification.person_user_id.in_(_linked_people(who)))
                .order_by(FamilyNotification.created_at.desc())
                .limit(limit)
            )
        ).all()
    return [
        {
            "id": str(n.id),
            "person": {"id": str(pid), "name": name},
            "kind": n.kind,
            "place_name": n.place_name,
            "details": n.details or {},
            "created_at": iso(n.created_at),
        }
        for n, pid, name in rows
    ]
