"""The website for family members (docs/API.md "Family").

Register, sign in, add the blind person they help (who signs in on the iPhone), start the plan
through the demo checkout, and fill the setup survey. A family member only ever sees the people
linked to them (care_links).
"""

from __future__ import annotations

import uuid
from typing import Any

from fastapi import APIRouter, HTTPException, Request, Response, status

from blinder.accounts.service import AccountError
from blinder.api.deps import FamilyAuth, ServicesDep, client_ip, rate_limit
from blinder.api.schemas import AddPersonBody, CheckoutBody, FamilyRegisterBody, FamilySignInBody, ProfileBody
from blinder.api.security import FAMILY_COOKIE, FAMILY_SESSION_DAYS, make_family_session
from blinder.api.serialize import iso
from blinder.api.services import Services
from blinder.db.models import PersonProfile, Subscription, User
from blinder.family.service import PRICE_CENTS, TRIAL_DAYS, Person
from blinder.logs import get_logger

router = APIRouter(prefix="/api/family")
log = get_logger(__name__)


def _fail(exc: AccountError) -> HTTPException:
    return HTTPException(exc.status, exc.detail)


def _set_session(response: Response, services: Services, user_id: uuid.UUID) -> None:
    response.set_cookie(
        FAMILY_COOKIE,
        make_family_session(services.settings.session_secret.get_secret_value(), user_id),
        max_age=FAMILY_SESSION_DAYS * 86400,
        httponly=True,
        samesite="lax",
        secure=services.settings.cookie_secure,
        path="/",
    )


def _user(user: User) -> dict[str, Any]:
    return {"id": str(user.id), "name": user.name, "email": user.email, "created_at": iso(user.created_at)}


def _subscription(sub: Subscription | None) -> dict[str, Any] | None:
    if sub is None:
        return None
    return {
        "plan": sub.plan,
        "status": sub.status,
        "price_cents": sub.price_cents,
        "currency": sub.currency,
        "trial_ends_at": iso(sub.trial_ends_at),
        "current_period_end": iso(sub.current_period_end),
        "card_brand": sub.card_brand,
        "card_last4": sub.card_last4,
        "demo": sub.demo,
        "canceled_at": iso(sub.canceled_at),
    }


def _profile(p: PersonProfile | None) -> dict[str, Any] | None:
    if p is None:
        return None
    return {
        "preferred_name": p.preferred_name,
        "vision": p.vision,
        "mobility_aid": p.mobility_aid,
        "languages": list(p.languages or []),
        "voice_speed": p.voice_speed,
        "detail_level": p.detail_level,
        "priorities": list(p.priorities or []),
        "usual_places": p.usual_places or [],
        "notes": p.notes,
        "completed_at": iso(p.completed_at),
        "updated_at": iso(p.updated_at),
    }


def _person(p: Person) -> dict[str, Any]:
    return {
        **_user(p.user),
        "relationship": p.relationship,
        "subscription": _subscription(p.subscription),
        "profile": _profile(p.profile),
        "phone": {"devices": p.devices, "last_seen_at": iso(p.last_seen_at)},
    }


async def _me(services: Services, user_id: uuid.UUID) -> dict[str, Any]:
    try:
        user = await services.family.get_family(user_id)
    except AccountError as exc:
        raise _fail(exc) from exc
    people = await services.family.people(user_id)
    return {
        "user": _user(user),
        "people": [_person(p) for p in people],
        "offer": {
            "plan": "sighter_plus",
            "price_cents": PRICE_CENTS,
            "currency": "usd",
            "trial_days": TRIAL_DAYS,
        },
    }


@router.post("/register", status_code=status.HTTP_201_CREATED)
async def register(
    body: FamilyRegisterBody, request: Request, response: Response, services: ServicesDep
) -> dict[str, Any]:
    rate_limit(services, "family-register", client_ip(request), per_minute=10 / 60, burst=10)
    try:
        user = await services.family.register(body.name, body.email, body.password)
    except AccountError as exc:
        raise _fail(exc) from exc
    _set_session(response, services, user.id)
    return await _me(services, user.id)


@router.post("/login")
async def login(
    body: FamilySignInBody, request: Request, response: Response, services: ServicesDep
) -> dict[str, Any]:
    rate_limit(services, "family-login", client_ip(request), per_minute=10)
    rate_limit(services, "family-login-email", body.email, per_minute=5)
    try:
        user = await services.family.sign_in(body.email, body.password)
    except AccountError as exc:
        if exc.status == status.HTTP_401_UNAUTHORIZED:
            log.warning("family.login_failed", ip=client_ip(request))
        raise _fail(exc) from exc
    _set_session(response, services, user.id)
    return await _me(services, user.id)


@router.post("/logout")
async def logout(response: Response) -> dict[str, bool]:
    response.delete_cookie(FAMILY_COOKIE, path="/")
    return {"ok": True}


@router.get("/me")
async def me(who: FamilyAuth, services: ServicesDep) -> dict[str, Any]:
    return await _me(services, who)


@router.post("/people", status_code=status.HTTP_201_CREATED)
async def add_person(
    body: AddPersonBody, who: FamilyAuth, request: Request, services: ServicesDep
) -> dict[str, Any]:
    rate_limit(services, "family-person", client_ip(request), per_minute=10 / 60, burst=10)
    try:
        await services.family.get_family(who)
        person = await services.family.add_person(
            who, body.name, body.relationship, body.email, body.password
        )
    except AccountError as exc:
        raise _fail(exc) from exc
    return {"id": str(person.id), **await _me(services, who)}


@router.post("/people/{person_id}/checkout")
async def checkout(
    person_id: uuid.UUID, body: CheckoutBody, who: FamilyAuth, services: ServicesDep
) -> dict[str, Any]:
    try:
        await services.family.checkout(who, person_id, body.card_brand, body.card_last4)
    except AccountError as exc:
        raise _fail(exc) from exc
    return await _me(services, who)


@router.post("/people/{person_id}/cancel")
async def cancel(person_id: uuid.UUID, who: FamilyAuth, services: ServicesDep) -> dict[str, Any]:
    try:
        await services.family.cancel(who, person_id)
    except AccountError as exc:
        raise _fail(exc) from exc
    return await _me(services, who)


@router.patch("/people/{person_id}/profile")
async def save_profile(
    person_id: uuid.UUID, body: ProfileBody, who: FamilyAuth, services: ServicesDep
) -> dict[str, Any]:
    answers = body.model_dump(exclude_unset=True, exclude={"complete"})
    try:
        await services.family.save_profile(who, person_id, answers, body.complete)
    except AccountError as exc:
        raise _fail(exc) from exc
    return await _me(services, who)
