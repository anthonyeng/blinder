"""Dashboard login (password -> HttpOnly session cookie) and phone pairing."""

from __future__ import annotations

import uuid
from datetime import UTC, datetime, timedelta
from typing import Any
from urllib.parse import quote

from fastapi import APIRouter, HTTPException, Request, Response, status
from sqlalchemy import select, update

from blinder.api.deps import Admin, ServicesDep, client_ip, rate_limit
from blinder.api.schemas import LoginBody, PairClaimBody
from blinder.api.security import (
    SESSION_COOKIE,
    SESSION_HOURS,
    check_password,
    hash_pairing_code,
    hash_token,
    make_session,
    new_device_token,
    new_pairing_code,
    verify_session,
)
from blinder.api.serialize import iso
from blinder.db.models import Device, PairingCode
from blinder.logs import get_logger

router = APIRouter(prefix="/api")
log = get_logger(__name__)

PAIRING_MINUTES = 5


@router.post("/auth/login")
async def login(
    body: LoginBody, request: Request, response: Response, services: ServicesDep
) -> dict[str, bool]:
    rate_limit(services, "login", client_ip(request), per_minute=5)
    if not check_password(body.password, services.settings.dashboard_password.get_secret_value()):
        log.warning("auth.login_failed", ip=client_ip(request))
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "wrong password")
    response.set_cookie(
        SESSION_COOKIE,
        make_session(services.settings.session_secret.get_secret_value()),
        max_age=SESSION_HOURS * 3600,
        httponly=True,
        samesite="lax",
        secure=services.settings.cookie_secure,
        path="/",
    )
    return {"ok": True}


@router.post("/auth/logout")
async def logout(response: Response) -> dict[str, bool]:
    response.delete_cookie(SESSION_COOKIE, path="/")
    return {"ok": True}


@router.get("/auth/me")
async def me(request: Request, services: ServicesDep) -> dict[str, str]:
    if verify_session(
        request.cookies.get(SESSION_COOKIE), services.settings.session_secret.get_secret_value()
    ):
        return {"role": "admin"}
    raise HTTPException(status.HTTP_401_UNAUTHORIZED, "not logged in")


@router.post("/pair/code")
async def pairing_code(_: Admin, services: ServicesDep) -> dict[str, Any]:
    code = new_pairing_code()
    expires = datetime.now(UTC) + timedelta(minutes=PAIRING_MINUTES)
    async with services.db.session() as s:
        s.add(
            PairingCode(
                code_hash=hash_pairing_code(code, services.settings.session_secret.get_secret_value()),
                expires_at=expires,
            )
        )
    server_url = services.settings.server_url_for_clients
    return {
        "code": code,
        "expires_at": iso(expires),
        "server_url": server_url,
        "qr": f"blinder://pair?server={quote(server_url, safe='')}&code={code}",
    }


@router.post("/pair/claim")
async def pair_claim(body: PairClaimBody, request: Request, services: ServicesDep) -> dict[str, Any]:
    rate_limit(services, "pair", client_ip(request), per_minute=5)
    now = datetime.now(UTC)
    code_hash = hash_pairing_code(body.code, services.settings.session_secret.get_secret_value())
    token = new_device_token()
    async with services.db.session() as s:
        claimed = (
            await s.execute(
                update(PairingCode)
                .where(
                    PairingCode.code_hash == code_hash,
                    PairingCode.used_at.is_(None),
                    PairingCode.expires_at > now,
                )
                .values(used_at=now)
                .returning(PairingCode.code_hash)
            )
        ).first()
        if claimed is None:
            raise HTTPException(status.HTTP_400_BAD_REQUEST, "invalid or expired code")
        device = Device(
            id=uuid.uuid4(), name=body.device_name, token_hash=hash_token(token), last_seen_at=now
        )
        s.add(device)
    log.info("pair.claimed", device_id=str(device.id))
    return {"device_id": str(device.id), "token": token, "server_time": iso(now)}


@router.get("/devices")
async def list_devices(_: Admin, services: ServicesDep) -> dict[str, Any]:
    async with services.db.session() as s:
        devices = (await s.execute(select(Device).order_by(Device.created_at.desc()))).scalars().all()
    return {
        "items": [
            {
                "id": str(d.id),
                "name": d.name,
                "created_at": iso(d.created_at),
                "last_seen_at": iso(d.last_seen_at),
                "revoked": d.revoked_at is not None,
            }
            for d in devices
        ]
    }


@router.delete("/devices/{device_id}", status_code=status.HTTP_204_NO_CONTENT)
async def revoke_device(device_id: uuid.UUID, _: Admin, services: ServicesDep) -> Response:
    async with services.db.session() as s:
        result = await s.execute(
            update(Device)
            .where(Device.id == device_id, Device.revoked_at.is_(None))
            .values(revoked_at=datetime.now(UTC))
        )
    if result.rowcount == 0:  # type: ignore[attr-defined]
        raise HTTPException(status.HTTP_404_NOT_FOUND, "no such active device")
    return Response(status_code=status.HTTP_204_NO_CONTENT)
