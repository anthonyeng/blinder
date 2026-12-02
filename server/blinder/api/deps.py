"""FastAPI dependencies: who is calling, and are they allowed to."""

from __future__ import annotations

import uuid
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from typing import Annotated, Literal

from fastapi import Depends, HTTPException, Request, status
from sqlalchemy import select, update

from blinder.accounts.service import can_use
from blinder.api.security import (
    FAMILY_COOKIE,
    SESSION_COOKIE,
    hash_token,
    verify_family_session,
    verify_session,
)
from blinder.api.services import Services
from blinder.db.models import Device, User
from blinder.family.service import plan_for_phone, subscription_allows_use


@dataclass(frozen=True)
class Principal:
    """Who is calling: the dashboard (admin), or a phone signed in to an account."""

    kind: Literal["admin", "device"]
    device_id: uuid.UUID | None = None
    user_id: uuid.UUID | None = None  # the phone's account (None for the dashboard)


def get_services(request: Request) -> Services:
    services: Services = request.app.state.services
    return services


ServicesDep = Annotated[Services, Depends(get_services)]

_LAST_SEEN_EVERY = timedelta(minutes=1)
_last_seen_cache: dict[uuid.UUID, datetime] = {}


def client_ip(request: Request) -> str:
    return request.client.host if request.client else "unknown"


def _is_admin(request: Request, services: Services) -> bool:
    return verify_session(
        request.cookies.get(SESSION_COOKIE), services.settings.session_secret.get_secret_value()
    )


async def _device(request: Request, services: Services, *, check_plan: bool = True) -> Principal | None:
    """The signed-in phone behind a Bearer token, or None. A disabled account gets a 403, an
    account whose plan has ended a 402 (unless `check_plan` is False: signing out and deleting
    the account always work). The first call of an account without a plan starts its trial."""
    header = request.headers.get("authorization", "")
    if not header.lower().startswith("bearer "):
        return None
    token = header[7:].strip()
    if not token:
        return None
    async with services.db.session() as s:
        row = (
            await s.execute(
                select(Device, User)
                .join(User, User.id == Device.user_id)
                .where(Device.token_hash == hash_token(token), Device.revoked_at.is_(None))
            )
        ).first()
        if row is None:
            return None
        device, user = row
        if not can_use(user):
            raise HTTPException(status.HTTP_403_FORBIDDEN, "account disabled")
        now = datetime.now(UTC)
        if check_plan:
            plan = await plan_for_phone(s, user.id, now)
            if not subscription_allows_use(plan, now):
                raise HTTPException(status.HTTP_402_PAYMENT_REQUIRED, "the plan for this account has ended")
        if now - _last_seen_cache.get(device.id, datetime.min.replace(tzinfo=UTC)) > _LAST_SEEN_EVERY:
            _last_seen_cache[device.id] = now
            await s.execute(update(Device).where(Device.id == device.id).values(last_seen_at=now))
        return Principal("device", device.id, user.id)


async def require_admin(request: Request, services: ServicesDep) -> Principal:
    if _is_admin(request, services):
        return Principal("admin")
    raise HTTPException(status.HTTP_401_UNAUTHORIZED, "login required")


async def require_device(request: Request, services: ServicesDep) -> Principal:
    if (phone := await _device(request, services)) is not None:
        return phone
    raise HTTPException(status.HTTP_401_UNAUTHORIZED, "sign in required")


async def require_device_any_plan(request: Request, services: ServicesDep) -> Principal:
    """A signed-in phone, whatever its plan: for signing out and deleting the account."""
    if (phone := await _device(request, services, check_plan=False)) is not None:
        return phone
    raise HTTPException(status.HTTP_401_UNAUTHORIZED, "sign in required")


async def require_any(request: Request, services: ServicesDep) -> Principal:
    if _is_admin(request, services):
        return Principal("admin")
    if (phone := await _device(request, services)) is not None:
        return phone
    raise HTTPException(status.HTTP_401_UNAUTHORIZED, "login or sign in required")


async def require_family(request: Request, services: ServicesDep) -> uuid.UUID:
    """The signed-in family member's account id (website session cookie)."""
    user_id = verify_family_session(
        request.cookies.get(FAMILY_COOKIE), services.settings.session_secret.get_secret_value()
    )
    if user_id is None:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "sign in required")
    return user_id


Admin = Annotated[Principal, Depends(require_admin)]
FamilyAuth = Annotated[uuid.UUID, Depends(require_family)]
DeviceAuth = Annotated[Principal, Depends(require_device)]
DeviceAuthAnyPlan = Annotated[Principal, Depends(require_device_any_plan)]
AnyAuth = Annotated[Principal, Depends(require_any)]


def rate_limit(
    services: Services, rule: str, key: str, per_minute: float, burst: float | None = None
) -> None:
    if not services.limiter.allow(rule, key, per_minute=per_minute, burst=burst):
        raise HTTPException(status.HTTP_429_TOO_MANY_REQUESTS, "too many requests, slow down")
