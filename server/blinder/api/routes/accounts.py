"""Accounts (docs/API.md).

The iPhone app: sign up / sign in with an email and a password, or Sign in with Apple; sign
out; delete the account and everything from it. The dashboard: list accounts, reset a
password (until the server can send "forgot password" emails), sign out every phone,
disable, delete.
"""

from __future__ import annotations

import uuid
from datetime import datetime
from typing import Any

from fastapi import APIRouter, HTTPException, Request, Response, status
from sqlalchemy import func, select

from blinder.accounts.apple import AppleTokenError
from blinder.accounts.service import AccountError, SignedIn
from blinder.api.deps import Admin, DeviceAuthAnyPlan, Principal, ServicesDep, client_ip, rate_limit
from blinder.api.livekit_rooms import remove_phones
from blinder.api.schemas import (
    AccountPatchBody,
    AppleSignInBody,
    NewPasswordBody,
    SignInBody,
    SignUpBody,
)
from blinder.api.serialize import account_json, admin_account_json
from blinder.api.services import Services
from blinder.db.models import Device, Frame, Question, User
from blinder.logs import get_logger

router = APIRouter(prefix="/api")
log = get_logger(__name__)


def _signed_in(result: SignedIn) -> dict[str, Any]:
    return {"token": result.token, "account": account_json(result.user)}


def _account_of(who: Principal) -> uuid.UUID:
    assert who.user_id is not None, "a signed-in phone always has an account"
    return who.user_id


# ---------------------------------------------------------------------- the phone app
@router.post("/account/signup", status_code=status.HTTP_201_CREATED)
async def sign_up(body: SignUpBody, request: Request, services: ServicesDep) -> dict[str, Any]:
    rate_limit(services, "signup", client_ip(request), per_minute=10 / 60, burst=10)
    try:
        result = await services.accounts.sign_up(body.email, body.password, body.name, body.device_name)
    except AccountError as exc:
        raise HTTPException(exc.status, exc.detail) from exc
    return _signed_in(result)


@router.post("/account/signin")
async def sign_in(body: SignInBody, request: Request, services: ServicesDep) -> dict[str, Any]:
    rate_limit(services, "signin", client_ip(request), per_minute=10)
    rate_limit(services, "signin-email", body.email, per_minute=5)
    try:
        result = await services.accounts.sign_in(body.email, body.password, body.device_name)
    except AccountError as exc:
        if exc.status == status.HTTP_401_UNAUTHORIZED:
            log.warning("account.signin_failed", ip=client_ip(request))
        raise HTTPException(exc.status, exc.detail) from exc
    return _signed_in(result)


@router.post("/account/apple")
async def sign_in_with_apple(
    body: AppleSignInBody, request: Request, services: ServicesDep
) -> dict[str, Any]:
    rate_limit(services, "apple", client_ip(request), per_minute=20)
    if not services.apple.configured:
        raise HTTPException(
            status.HTTP_503_SERVICE_UNAVAILABLE, "Sign in with Apple is not set up on this server"
        )
    try:
        identity = await services.apple.verify(body.identity_token, body.nonce)
    except AppleTokenError as exc:
        log.warning("account.apple_rejected", reason=str(exc)[:200], ip=client_ip(request))
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Apple sign-in could not be verified") from exc
    try:
        result = await services.accounts.sign_in_with_apple(identity, body.name, body.device_name)
    except AccountError as exc:
        raise HTTPException(exc.status, exc.detail) from exc
    return {**_signed_in(result), "created": result.created}


@router.get("/account")
async def my_account(who: DeviceAuthAnyPlan, services: ServicesDep) -> dict[str, Any]:
    return account_json(await services.accounts.get(_account_of(who)))


@router.post("/account/signout", status_code=status.HTTP_204_NO_CONTENT)
async def sign_out(who: DeviceAuthAnyPlan, services: ServicesDep) -> Response:
    assert who.device_id is not None
    await services.accounts.sign_out_device(who.device_id)
    await remove_phones(services.settings, _account_of(who), [who.device_id])
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.delete("/account", status_code=status.HTTP_204_NO_CONTENT)
async def delete_my_account(who: DeviceAuthAnyPlan, services: ServicesDep) -> Response:
    user_id = _account_of(who)
    _deleted, phones = await services.accounts.delete(user_id)
    await remove_phones(services.settings, user_id, phones)
    return Response(status_code=status.HTTP_204_NO_CONTENT)


# ---------------------------------------------------------------------- the dashboard
async def _admin_rows(services: Services, user_ids: list[uuid.UUID] | None = None) -> list[dict[str, Any]]:
    """AccountAdmin rows (all accounts, newest first, or just `user_ids`)."""

    def only(column: Any) -> Any:
        return column.in_(user_ids) if user_ids is not None else True

    async with services.db.session() as s:
        users = (
            (await s.execute(select(User).where(only(User.id)).order_by(User.created_at.desc())))
            .scalars()
            .all()
        )
        phones: dict[uuid.UUID, int] = dict(
            (
                await s.execute(
                    select(Device.user_id, func.count())
                    .where(only(Device.user_id), Device.revoked_at.is_(None))
                    .group_by(Device.user_id)
                )
            ).all()
        )
        seen: dict[uuid.UUID, datetime | None] = dict(
            (
                await s.execute(
                    select(Device.user_id, func.max(Device.last_seen_at))
                    .where(only(Device.user_id))
                    .group_by(Device.user_id)
                )
            ).all()
        )
        frames: dict[uuid.UUID, int] = dict(
            (
                await s.execute(
                    select(Frame.user_id, func.count()).where(only(Frame.user_id)).group_by(Frame.user_id)
                )
            ).all()  # type: ignore[arg-type]
        )
        questions: dict[uuid.UUID, int] = dict(
            (
                await s.execute(
                    select(Question.user_id, func.count())
                    .where(only(Question.user_id))
                    .group_by(Question.user_id)
                )
            ).all()  # type: ignore[arg-type]
        )
    return [
        admin_account_json(
            u,
            devices=phones.get(u.id, 0),
            last_seen_at=seen.get(u.id),
            frames=frames.get(u.id, 0),
            questions=questions.get(u.id, 0),
        )
        for u in users
    ]


@router.get("/accounts")
async def list_accounts(_: Admin, services: ServicesDep) -> dict[str, Any]:
    return {"items": await _admin_rows(services)}


@router.patch("/accounts/{user_id}")
async def update_account(
    user_id: uuid.UUID, body: AccountPatchBody, _: Admin, services: ServicesDep
) -> dict[str, Any]:
    try:
        _updated, signed_out = await services.accounts.set_disabled(user_id, body.disabled)
    except AccountError as exc:
        raise HTTPException(exc.status, exc.detail) from exc
    await remove_phones(services.settings, user_id, signed_out)
    log.info("account.disabled" if body.disabled else "account.enabled", user_id=str(user_id))
    return (await _admin_rows(services, [user_id]))[0]


@router.post("/accounts/{user_id}/password", status_code=status.HTTP_204_NO_CONTENT)
async def reset_password(
    user_id: uuid.UUID, body: NewPasswordBody, _: Admin, services: ServicesDep
) -> Response:
    try:
        signed_out = await services.accounts.set_password(user_id, body.password)
    except AccountError as exc:
        raise HTTPException(exc.status, exc.detail) from exc
    await remove_phones(services.settings, user_id, signed_out)
    log.info("account.password_reset", user_id=str(user_id))
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.post("/accounts/{user_id}/signout", status_code=status.HTTP_204_NO_CONTENT)
async def sign_out_account(user_id: uuid.UUID, _: Admin, services: ServicesDep) -> Response:
    try:
        await services.accounts.get(user_id)
    except AccountError as exc:
        raise HTTPException(exc.status, exc.detail) from exc
    await remove_phones(services.settings, user_id, await services.accounts.sign_out_everywhere(user_id))
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.delete("/accounts/{user_id}", status_code=status.HTTP_204_NO_CONTENT)
async def delete_account(user_id: uuid.UUID, _: Admin, services: ServicesDep) -> Response:
    try:
        _deleted, phones = await services.accounts.delete(user_id)
    except AccountError as exc:
        raise HTTPException(exc.status, exc.detail) from exc
    await remove_phones(services.settings, user_id, phones)
    return Response(status_code=status.HTTP_204_NO_CONTENT)
