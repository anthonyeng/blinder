"""Dashboard login (password -> HttpOnly session cookie). Phones sign in to accounts: accounts.py."""

from __future__ import annotations

from fastapi import APIRouter, HTTPException, Request, Response, status

from blinder.api.deps import ServicesDep, client_ip, rate_limit
from blinder.api.schemas import LoginBody
from blinder.api.security import (
    SESSION_COOKIE,
    SESSION_HOURS,
    check_password,
    make_session,
    verify_session,
)
from blinder.logs import get_logger

router = APIRouter(prefix="/api")
log = get_logger(__name__)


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
