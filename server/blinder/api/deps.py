"""FastAPI dependencies: who is calling, and are they allowed to."""

from __future__ import annotations

import uuid
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from typing import Annotated, Literal

from fastapi import Depends, HTTPException, Request, status
from sqlalchemy import select, update

from blinder.api.security import SESSION_COOKIE, hash_token, verify_session
from blinder.api.services import Services
from blinder.db.models import Device


@dataclass(frozen=True)
class Principal:
    kind: Literal["admin", "device"]
    device_id: uuid.UUID | None = None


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


async def _device(request: Request, services: Services) -> uuid.UUID | None:
    header = request.headers.get("authorization", "")
    if not header.lower().startswith("bearer "):
        return None
    token = header[7:].strip()
    if not token:
        return None
    async with services.db.session() as s:
        device = (
            await s.execute(
                select(Device).where(Device.token_hash == hash_token(token), Device.revoked_at.is_(None))
            )
        ).scalar_one_or_none()
        if device is None:
            return None
        now = datetime.now(UTC)
        if now - _last_seen_cache.get(device.id, datetime.min.replace(tzinfo=UTC)) > _LAST_SEEN_EVERY:
            _last_seen_cache[device.id] = now
            await s.execute(update(Device).where(Device.id == device.id).values(last_seen_at=now))
        return device.id


async def require_admin(request: Request, services: ServicesDep) -> Principal:
    if _is_admin(request, services):
        return Principal("admin")
    raise HTTPException(status.HTTP_401_UNAUTHORIZED, "login required")


async def require_device(request: Request, services: ServicesDep) -> Principal:
    device_id = await _device(request, services)
    if device_id is not None:
        return Principal("device", device_id)
    raise HTTPException(status.HTTP_401_UNAUTHORIZED, "device token required")


async def require_any(request: Request, services: ServicesDep) -> Principal:
    if _is_admin(request, services):
        return Principal("admin")
    device_id = await _device(request, services)
    if device_id is not None:
        return Principal("device", device_id)
    raise HTTPException(status.HTTP_401_UNAUTHORIZED, "login or device token required")


Admin = Annotated[Principal, Depends(require_admin)]
DeviceAuth = Annotated[Principal, Depends(require_device)]
AnyAuth = Annotated[Principal, Depends(require_any)]


def rate_limit(
    services: Services, rule: str, key: str, per_minute: float, burst: float | None = None
) -> None:
    if not services.limiter.allow(rule, key, per_minute=per_minute, burst=burst):
        raise HTTPException(status.HTTP_429_TOO_MANY_REQUESTS, "too many requests, slow down")
