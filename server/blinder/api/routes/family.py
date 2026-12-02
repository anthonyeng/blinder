"""The website for family members (docs/API.md "Family").

Register, sign in, add the blind person they help (who signs in on the iPhone), start the plan
through the demo checkout, fill the setup survey, and watch that person's camera live. A family
member only ever sees the people linked to them (care_links): their live video room, their HLS
replay and their WebSocket events, never anyone else's.
"""

from __future__ import annotations

import asyncio
import secrets
import uuid
from datetime import UTC, datetime, timedelta
from typing import Any

from fastapi import APIRouter, HTTPException, Request, Response, WebSocket, WebSocketDisconnect, status

from blinder.accounts.service import AccountError
from blinder.api.deps import FamilyAuth, ServicesDep, client_ip, rate_limit
from blinder.api.routes.streaming import livekit_token, proxy_hls, require_hls
from blinder.api.schemas import AddPersonBody, CheckoutBody, FamilyRegisterBody, FamilySignInBody, ProfileBody
from blinder.api.security import (
    FAMILY_COOKIE,
    FAMILY_SESSION_DAYS,
    make_family_session,
    verify_family_session,
)
from blinder.api.serialize import iso
from blinder.api.services import Services
from blinder.db.models import PersonProfile, Subscription, User
from blinder.family.service import PRICE_CENTS, TRIAL_DAYS, Person, subscription_allows_use
from blinder.ingest.rooms import person_room
from blinder.logs import get_logger

router = APIRouter(prefix="/api/family")
log = get_logger(__name__)

# A family viewer's LiveKit token: enough to join and reconnect; the page asks for a new one on
# every (re)connect, so a link or plan that ends stops new joins within this time.
FAMILY_TOKEN_TTL = timedelta(minutes=15)
SCOPE_REFRESH_SECONDS = 60.0  # the family WebSocket re-reads the care links this often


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


# ---------------------------------------------------------------------- live video (one person)
async def _linked_person(services: Services, who: uuid.UUID, person_id: uuid.UUID) -> Person:
    """The person `person_id` if linked to this family member (401 for a disabled or missing
    family account, 404 for anyone else, the same answer whether or not the person exists)."""
    try:
        await services.family.get_family(who)
    except AccountError as exc:
        raise _fail(exc) from exc
    for person in await services.family.people(who):
        if person.user.id == person_id:
            return person
    raise HTTPException(status.HTTP_404_NOT_FOUND, "no such person")


async def _watchable(services: Services, who: uuid.UUID, person_id: uuid.UUID) -> Person:
    person = await _linked_person(services, who, person_id)
    if not services.settings.live_video:  # lite mode, or cloud mode without LiveKit Cloud
        raise HTTPException(
            status.HTTP_409_CONFLICT, f"live video is off: the server runs in {services.settings.mode} mode"
        )
    if not subscription_allows_use(person.subscription, datetime.now(UTC)):
        raise HTTPException(status.HTTP_402_PAYMENT_REQUIRED, "the plan for this person has ended")
    return person


@router.post("/people/{person_id}/live-token")
async def live_token(person_id: uuid.UUID, who: FamilyAuth, services: ServicesDep) -> dict[str, Any]:
    """A LiveKit token to watch this person's camera: their room only (`person-<id>`), subscribe
    only (no camera, microphone or data from the browser), hidden from the phone and the other
    viewers, valid FAMILY_TOKEN_TTL to join. Every phone in that room is this person's (the
    server puts each phone in its own account's room), so the browser cannot receive anyone
    else's video, audio, detections or verdicts."""
    rate_limit(services, "family-live", str(who), per_minute=30)
    person = await _watchable(services, who, person_id)
    identity = f"family-{who.hex[:8]}-{secrets.token_hex(4)}"
    log.info("family.live_token", family_id=str(who), person_id=str(person.user.id))
    return livekit_token(
        services.settings,
        identity,
        person_room(person.user.id),
        publish=False,
        hidden=True,
        ttl=FAMILY_TOKEN_TTL,
    )


@router.get("/people/{person_id}/hls/{name}")
async def live_hls(
    person_id: uuid.UUID, name: str, request: Request, who: FamilyAuth, services: ServicesDep
) -> Response:
    """The person's LL-HLS replay of the last minute (and the backup player): the same files as
    the team's GET /api/live/hls/<user_id>/..., for a linked person only."""
    await _watchable(services, who, person_id)
    require_hls(services.settings)
    return await proxy_hls(person_id, name, request.url.query)


async def _scope(services: Services, who: uuid.UUID) -> frozenset[uuid.UUID]:
    """The people this family member may hear about (raises AccountError when signed out)."""
    await services.family.get_family(who)
    return frozenset(p.user.id for p in await services.family.people(who))


@router.websocket("/ws")
async def family_websocket(ws: WebSocket) -> None:
    """Live events for the family website: Claude's `scene` and `danger_alert` changes, only
    about the people linked to this family member (filtered by the server's EventHub). Client
    -> server: `ping`, and `watch` with one of their people (Claude's scene check runs for it)."""
    services: Services = ws.app.state.services
    await ws.accept()
    who = verify_family_session(
        ws.cookies.get(FAMILY_COOKIE), services.settings.session_secret.get_secret_value()
    )
    try:
        scope = await _scope(services, who) if who is not None else None
    except AccountError:
        scope = None
    if who is None or scope is None:
        await ws.close(code=4401, reason="sign in required")
        return
    hub = ws.app.state.hub
    queue = hub.subscribe(scope)

    async def receive() -> None:
        while True:
            message = await ws.receive_json()
            if not isinstance(message, dict):
                continue
            if message.get("type") == "ping":
                await ws.send_json({"type": "pong"})
            elif message.get("type") == "watch":
                try:
                    watched = uuid.UUID(str(message["user_id"])) if message.get("user_id") else None
                except ValueError:
                    watched = None
                hub.watch(queue, watched)  # ignored for anyone not linked to this family member

    async def refresh() -> None:
        while True:
            await asyncio.sleep(SCOPE_REFRESH_SECONDS)
            hub.rescope(queue, await _scope(services, who))  # AccountError ends the socket

    receiver = asyncio.create_task(receive())
    refresher = asyncio.create_task(refresh())
    try:
        await ws.send_json({"type": "hello", "people": sorted(str(p) for p in scope)})
        while True:
            getter = asyncio.create_task(queue.get())
            done, _ = await asyncio.wait({getter, receiver, refresher}, return_when=asyncio.FIRST_COMPLETED)
            if receiver in done or refresher in done:
                getter.cancel()
                break
            await ws.send_json(getter.result())
        if refresher.done() and not refresher.cancelled() and refresher.exception() is not None:
            await ws.close(code=4401, reason="sign in required")
    except (WebSocketDisconnect, RuntimeError):
        pass
    finally:
        receiver.cancel()
        refresher.cancel()
        hub.unsubscribe(queue)
