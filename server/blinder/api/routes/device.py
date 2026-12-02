"""The phone's side of the family panel (docs/API.md "Family panel"; contract
.run/contracts/family-admin-contract.md).

The signed-in iPhone of a blind person (role `person`, device token like /api/ask) reports its
status and location, fetches the family's messages, says when it spoke one aloud, and sends the
person's voice reply. GET /api/device/features (remote switches) is the admin panel's, elsewhere.
"""

from __future__ import annotations

import uuid
from datetime import UTC, datetime
from typing import Annotated, Any, Literal

from fastapi import APIRouter, Depends, HTTPException, Response, status
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, field_validator
from sqlalchemy import func, select, update

from blinder.api.deps import DeviceAuth, Principal, ServicesDep, rate_limit
from blinder.api.serialize import iso
from blinder.db.models import FamilyMessage, User
from blinder.familypanel.geofence import Fix
from blinder.familypanel.service import StatusReport, record_locations, record_status
from blinder.logs import get_logger

router = APIRouter(prefix="/api/device")
log = get_logger(__name__)

MAX_MESSAGES_PER_FETCH = 20
_roles: dict[uuid.UUID, str] = {}  # an account's role never changes


# ---------------------------------------------------------------------- bodies
class _Body(BaseModel):
    model_config = ConfigDict(extra="ignore")  # a newer phone may send more


class StatusBody(_Body):
    battery_level: float | None = Field(default=None, le=1)
    battery_state: Literal["unplugged", "charging", "full", "unknown"] | None = None
    camera_on: bool = False
    streaming: bool = False
    thermal: Literal["nominal", "fair", "serious", "critical"] | None = None
    network: Literal["wifi", "cellular", "wired", "none"] | None = None
    app_version: str | None = Field(default=None, max_length=32)

    @field_validator("battery_level")
    @classmethod
    def _unknown_level(cls, value: float | None) -> float | None:
        # iOS says -1 when it does not know the level.
        return None if value is None or value < 0 else value


class PointBody(_Body):
    latitude: float = Field(ge=-90, le=90)
    longitude: float = Field(ge=-180, le=180)
    accuracy_m: float | None = Field(default=None, ge=0, le=100_000)
    recorded_at: AwareDatetime


class LocationBody(_Body):
    points: list[PointBody] = Field(min_length=1, max_length=20)


class ReplyBody(_Body):
    text: str = Field(min_length=1, max_length=500)
    language: Literal["en", "fr", "ar"] | None = None
    in_reply_to: uuid.UUID | None = None

    @field_validator("text")
    @classmethod
    def _not_blank(cls, value: str) -> str:
        value = value.strip()
        if not value:
            raise ValueError("text is empty")
        return value


# ---------------------------------------------------------------------- who
async def require_person_phone(who: DeviceAuth, services: ServicesDep) -> Principal:
    """A signed-in phone whose account is a blind person's (a family account never gets here,
    but the rule is checked, not assumed)."""
    assert who.user_id is not None
    role = _roles.get(who.user_id)
    if role is None:
        async with services.db.session() as s:
            role = (await s.execute(select(User.role).where(User.id == who.user_id))).scalar_one_or_none()
        if role is not None:
            _roles[who.user_id] = role
    if role != "person":
        raise HTTPException(status.HTTP_403_FORBIDDEN, "only a person's phone can do this")
    return who


PersonPhone = Annotated[Principal, Depends(require_person_phone)]


def _ids(who: Principal) -> tuple[uuid.UUID, uuid.UUID]:
    assert who.user_id is not None and who.device_id is not None
    return who.user_id, who.device_id


# ---------------------------------------------------------------------- status and location
@router.post("/status", status_code=status.HTTP_204_NO_CONTENT)
async def device_status(body: StatusBody, who: PersonPhone, services: ServicesDep) -> Response:
    person_id, device_id = _ids(who)
    rate_limit(services, "device-status", str(device_id), per_minute=30, burst=20)
    report = StatusReport(
        battery_level=body.battery_level,
        battery_state=body.battery_state,
        camera_on=body.camera_on,
        streaming=body.streaming,
        thermal=body.thermal,
        network=body.network,
        app_version=body.app_version,
    )
    await record_status(services.db, device_id, person_id, report, datetime.now(UTC))
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.post("/location", status_code=status.HTTP_204_NO_CONTENT)
async def device_location(body: LocationBody, who: PersonPhone, services: ServicesDep) -> Response:
    person_id, device_id = _ids(who)
    rate_limit(services, "device-location", str(device_id), per_minute=20, burst=10)
    fixes = sorted(
        (Fix(p.latitude, p.longitude, p.accuracy_m, p.recorded_at.astimezone(UTC)) for p in body.points),
        key=lambda f: f.recorded_at,
    )
    await record_locations(services.db, person_id, device_id, fixes, datetime.now(UTC))
    return Response(status_code=status.HTTP_204_NO_CONTENT)


# ---------------------------------------------------------------------- messages
@router.get("/messages")
async def device_messages(who: PersonPhone, services: ServicesDep) -> dict[str, Any]:
    """The family's messages not delivered yet (oldest first), now marked delivered."""
    person_id, device_id = _ids(who)
    rate_limit(services, "device-messages", str(device_id), per_minute=30, burst=10)
    now = datetime.now(UTC)
    async with services.db.session() as s:
        rows = (
            await s.execute(
                select(FamilyMessage, User.name)
                .outerjoin(User, User.id == FamilyMessage.sender_user_id)
                .where(
                    FamilyMessage.person_user_id == person_id,
                    FamilyMessage.direction == "to_person",
                    FamilyMessage.delivered_at.is_(None),
                )
                .order_by(FamilyMessage.created_at)
                .limit(MAX_MESSAGES_PER_FETCH)
                .with_for_update(of=FamilyMessage, skip_locked=True)
            )
        ).all()
        for message, _ in rows:
            message.delivered_at = now
    if rows:
        log.info("device.messages_delivered", person_id=str(person_id), count=len(rows))
    return {
        "messages": [
            {
                "id": str(m.id),
                "text": m.text,
                "from_name": (name or "Your family").split()[0],
                "language": m.language or "en",
                "created_at": iso(m.created_at),
            }
            for m, name in rows
        ]
    }


@router.post("/messages/{message_id}/spoken", status_code=status.HTTP_204_NO_CONTENT)
async def device_message_spoken(message_id: uuid.UUID, who: PersonPhone, services: ServicesDep) -> Response:
    person_id, device_id = _ids(who)
    rate_limit(services, "device-spoken", str(device_id), per_minute=60, burst=20)
    now = datetime.now(UTC)
    async with services.db.session() as s:
        found = (
            await s.execute(
                update(FamilyMessage)
                .where(
                    FamilyMessage.id == message_id,
                    FamilyMessage.person_user_id == person_id,
                    FamilyMessage.direction == "to_person",
                )
                .values(
                    spoken_at=func.coalesce(FamilyMessage.spoken_at, now),
                    delivered_at=func.coalesce(FamilyMessage.delivered_at, now),
                )
                .returning(FamilyMessage.id)
            )
        ).scalar_one_or_none()
    if found is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "no such message")
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.post("/messages/reply", status_code=status.HTTP_201_CREATED)
async def device_message_reply(body: ReplyBody, who: PersonPhone, services: ServicesDep) -> dict[str, str]:
    """The person's voice reply (already transcribed by the phone). Answering a message also
    counts as having heard it."""
    person_id, device_id = _ids(who)
    rate_limit(services, "device-reply", str(device_id), per_minute=20, burst=5)
    now = datetime.now(UTC)
    message = FamilyMessage(
        id=uuid.uuid4(),
        person_user_id=person_id,
        sender_user_id=person_id,
        direction="from_person",
        text=body.text,
        language=body.language,
        created_at=now,
    )
    async with services.db.session() as s:
        s.add(message)
        if body.in_reply_to is not None:
            await s.execute(
                update(FamilyMessage)
                .where(
                    FamilyMessage.id == body.in_reply_to,
                    FamilyMessage.person_user_id == person_id,
                    FamilyMessage.direction == "to_person",
                )
                .values(
                    spoken_at=func.coalesce(FamilyMessage.spoken_at, now),
                    delivered_at=func.coalesce(FamilyMessage.delivered_at, now),
                )
            )
    log.info("device.message_reply", person_id=str(person_id), chars=len(body.text))
    return {"id": str(message.id)}
