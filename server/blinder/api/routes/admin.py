"""The admin panel (/admin on the website): overview, users, AI cost + system health, remote feature
switches, audit log. docs/API.md "Admin panel".

Every route needs the team's dashboard session (the same `Admin` check as the console), and every
write is logged to `admin_audit` (who, what, which account, details). Plans here are the demo plans
of the family website: nothing is ever charged.
"""

from __future__ import annotations

import os
import secrets
import shutil
import uuid
from datetime import UTC, datetime, timedelta
from typing import Any, Literal

from fastapi import APIRouter, HTTPException, Query, Response, status
from pydantic import BaseModel, Field
from sqlalchemy import Date, Float, and_, cast, func, or_, select, text
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession

from blinder.accounts.service import AccountError
from blinder.api.deps import Admin, ServicesDep
from blinder.api.livekit_rooms import remove_phones
from blinder.api.serialize import iso
from blinder.api.services import Services
from blinder.db.models import (
    AdminAudit,
    AiUsage,
    Alert,
    CareLink,
    DangerAlert,
    Device,
    FeatureFlag,
    Frame,
    Heartbeat,
    Question,
    Subscription,
    User,
)
from blinder.family.service import PLAN, PRICE_CENTS, TRIAL_DAYS, subscription_allows_use
from blinder.logs import get_logger

router = APIRouter(prefix="/api/admin")
log = get_logger(__name__)

ACTOR = "admin"  # the team's dashboard session has no per-person identity
DAYS = 14  # charts: the last 14 days
LIVE_WITHIN = timedelta(minutes=2)  # a phone that called in within 2 minutes is "live"
HEARTBEAT_STALE = timedelta(seconds=90)

# Remote feature switches (docs/API.md, .run/contracts/family-admin-contract.md): the phone's
# Settings switches "feature.<key>". Groups as the phone shows them.
FEATURES: list[dict[str, str]] = [
    {"key": "soundAlerts", "label": "Sound alerts", "group": "Sound + 3D-audio finder"},
    {"key": "objectFinder", "label": "Object finder (3D audio)", "group": "Sound + 3D-audio finder"},
    {"key": "depth", "label": "Depth (distances)", "group": "Vision"},
    {"key": "pointing", "label": "Pointing", "group": "Vision"},
    {"key": "documents", "label": "Documents", "group": "Vision"},
    {"key": "colors", "label": "Colors", "group": "Image"},
    {"key": "light", "label": "Light", "group": "Image"},
    {"key": "pedestrianLight", "label": "Pedestrian light", "group": "Image"},
    {"key": "narration", "label": "Narration", "group": "Narration + photo"},
    {"key": "photoDescribe", "label": "Describe a photo", "group": "Narration + photo"},
    {"key": "locationSharing", "label": "Share my location with my family", "group": "Family link"},
    {"key": "familyMessages", "label": "Family messages", "group": "Family link"},
    # Server side (blinder/ask/pipeline.py): off = plain answers, no chat, no conversation memory.
    {"key": "personMode", "label": "Person mode (warm companion, chat)", "group": "Answers"},
]
FEATURE_KEYS = frozenset(f["key"] for f in FEATURES)


# ---------------------------------------------------------------------- helpers
def _day(dt: datetime) -> str:
    return dt.astimezone(UTC).date().isoformat()


def _days(now: datetime, n: int = DAYS) -> list[str]:
    today = now.astimezone(UTC).date()
    return [(today - timedelta(days=n - 1 - i)).isoformat() for i in range(n)]


def _utc_day(column: Any) -> Any:
    """The UTC calendar day of a timestamp column (for per-day charts)."""
    return cast(func.timezone("UTC", column), Date)


def _series(now: datetime, counts: dict[str, int]) -> list[dict[str, Any]]:
    return [{"day": d, "count": int(counts.get(d, 0))} for d in _days(now)]


async def _audit(
    s: AsyncSession,
    action: str,
    *,
    target: User | None = None,
    target_id: uuid.UUID | None = None,
    target_email: str | None = None,
    details: dict[str, Any] | None = None,
) -> None:
    s.add(
        AdminAudit(
            actor=ACTOR,
            action=action,
            target_user_id=target.id if target is not None else target_id,
            target_email=target.email if target is not None else target_email,
            details=details or {},
        )
    )
    log.info("admin." + action, target=str(target.id if target else target_id), details=details or {})


async def _audit_now(services: Services, action: str, **kwargs: Any) -> None:
    async with services.db.session() as s:
        await _audit(s, action, **kwargs)


async def _user(s: AsyncSession, user_id: uuid.UUID) -> User:
    user = await s.get(User, user_id)
    if user is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "no such account")
    return user


def _plan_json(sub: Subscription | None, now: datetime) -> dict[str, Any] | None:
    if sub is None:
        return None
    return {
        "id": str(sub.id),
        "plan": sub.plan,
        "status": sub.status,
        "price_cents": sub.price_cents,
        "currency": sub.currency,
        "trial_ends_at": iso(sub.trial_ends_at),
        "current_period_end": iso(sub.current_period_end),
        "canceled_at": iso(sub.canceled_at),
        "created_at": iso(sub.created_at),
        "card_brand": sub.card_brand,
        "card_last4": sub.card_last4,
        "demo": sub.demo,
        "payer_user_id": str(sub.payer_user_id) if sub.payer_user_id else None,
        "allows_use": subscription_allows_use(sub, now),
    }


def _plan_state(sub: Subscription | None, now: datetime) -> str:
    """none | trialing | active | canceled | past_due | ended (a trial or paid month that ran out)."""
    if sub is None:
        return "none"
    if sub.status in ("trialing", "active") and not subscription_allows_use(sub, now):
        return "ended"
    return sub.status


def _sign_in(user: User) -> list[str]:
    methods = []
    if user.apple_sub:
        methods.append("apple")
    if user.password_hash:
        methods.append("password")
    return methods


# ---------------------------------------------------------------------- overview
@router.get("/overview")
async def overview(_: Admin, services: ServicesDep) -> dict[str, Any]:
    now = datetime.now(UTC)
    since = datetime.combine(now.date() - timedelta(days=DAYS - 1), datetime.min.time(), tzinfo=UTC)
    async with services.db.session() as s:
        roles = dict((await s.execute(select(User.role, func.count()).group_by(User.role))).all())
        people = (
            await s.execute(
                select(User.id, Subscription)
                .outerjoin(Subscription, Subscription.person_user_id == User.id)
                .where(User.role == "person")
            )
        ).all()
        signup_day = _utc_day(User.created_at)
        signup_rows = (
            await s.execute(
                select(signup_day, User.role, func.count())
                .where(User.created_at >= since)
                .group_by(signup_day, User.role)
            )
        ).all()
        question_day = _utc_day(Question.asked_at)
        question_rows = (
            await s.execute(
                select(question_day, func.count()).where(Question.asked_at >= since).group_by(question_day)
            )
        ).all()
        danger_day = _utc_day(DangerAlert.created_at)
        danger_rows = (
            await s.execute(
                select(danger_day, func.count()).where(DangerAlert.created_at >= since).group_by(danger_day)
            )
        ).all()
        total_ms = cast(Question.latency_ms["total"].astext, Float)
        first_ms = cast(Question.latency_ms["first_sentence"].astext, Float)
        week = now - timedelta(days=7)
        median_total, median_first, answered = (
            await s.execute(
                select(
                    func.percentile_cont(0.5).within_group(total_ms),
                    func.percentile_cont(0.5).within_group(first_ms),
                    func.count(),
                ).where(Question.asked_at >= week, Question.said_not_sure.is_(False))
            )
        ).one()
        phones = await _phones_live(s, now)

    plans: dict[str, int] = dict.fromkeys(("trialing", "active", "canceled", "past_due", "ended", "none"), 0)
    mrr = 0
    for _id, sub in people:
        state = _plan_state(sub, now)
        plans[state] = plans.get(state, 0) + 1
        if sub is not None and state in ("trialing", "active"):
            mrr += sub.price_cents
    signups: dict[str, dict[str, int]] = {}
    for day, role, count in signup_rows:
        signups.setdefault(day.isoformat(), {})[role] = int(count)
    return {
        "generated_at": iso(now),
        "families": int(roles.get("family", 0)),
        "people": int(roles.get("person", 0)),
        "plans": plans,
        "demo_revenue": {
            "mrr_cents": mrr,
            "currency": "usd",
            "note": "demo, never charged: active and trialing plans at their monthly price",
        },
        "signups_per_day": [
            {
                "day": d,
                "families": signups.get(d, {}).get("family", 0),
                "people": signups.get(d, {}).get("person", 0),
            }
            for d in _days(now)
        ],
        "questions_per_day": _series(now, {d.isoformat(): c for d, c in question_rows}),
        "danger_alerts_per_day": _series(now, {d.isoformat(): c for d, c in danger_rows}),
        "answers_last_7_days": int(answered),
        "median_answer_ms": round(median_total) if median_total is not None else None,
        "median_first_sentence_ms": round(median_first) if median_first is not None else None,
        "phones_live": phones,
    }


async def _phones_live(s: AsyncSession, now: datetime) -> dict[str, Any]:
    """Phones that called the server (devices.last_seen_at), reported their status
    (device_status) or are publishing video to the ingest (its heartbeat) in the last 2 minutes."""
    cutoff = now - LIVE_WITHIN
    found: dict[str, dict[str, Any]] = {}
    rows = (
        await s.execute(
            select(Device.id, Device.name, Device.user_id, Device.last_seen_at, User.email, User.name)
            .join(User, User.id == Device.user_id)
            .where(Device.revoked_at.is_(None), Device.last_seen_at >= cutoff)
        )
    ).all()
    for device_id, name, user_id, seen, email, user_name in rows:
        found[str(device_id)] = {
            "device_id": str(device_id),
            "device_name": name,
            "user_id": str(user_id),
            "email": email,
            "name": user_name,
            "last_seen_at": iso(seen),
            "streaming": False,
            "camera_on": None,
            "battery_level": None,
        }
    status_rows = (
        await s.execute(
            text(
                "SELECT ds.device_id, ds.user_id, ds.reported_at, ds.camera_on, ds.streaming,"
                " ds.battery_level, d.name, u.email, u.name"
                " FROM device_status ds JOIN devices d ON d.id = ds.device_id"
                " JOIN users u ON u.id = ds.user_id"
                " WHERE ds.reported_at >= :cutoff AND d.revoked_at IS NULL"
            ),
            {"cutoff": cutoff},
        )
    ).all()
    for device_id, user_id, reported, camera_on, streaming, battery, name, email, user_name in status_rows:
        entry = found.setdefault(
            str(device_id),
            {
                "device_id": str(device_id),
                "device_name": name,
                "user_id": str(user_id),
                "email": email,
                "name": user_name,
                "last_seen_at": iso(reported),
            },
        )
        entry.update(camera_on=camera_on, streaming=bool(streaming), battery_level=battery)
    ingest = await s.get(Heartbeat, "ingest")
    publishing: list[str] = []
    if ingest is not None and now - ingest.last_seen_at < HEARTBEAT_STALE:
        for phone in ingest.info.get("phones", []) if isinstance(ingest.info, dict) else []:
            phone_id = str(phone.get("device_id", "")) if isinstance(phone, dict) else ""
            if phone_id:
                publishing.append(phone_id)
                if phone_id in found:
                    found[phone_id]["streaming"] = True
    return {
        "count": len(found),
        "streaming": sum(1 for p in found.values() if p.get("streaming")),
        "publishing_video": len(publishing),
        "phones": sorted(found.values(), key=lambda p: p.get("last_seen_at") or "", reverse=True),
    }


# ---------------------------------------------------------------------- users
@router.get("/users")
async def list_users(
    _: Admin,
    services: ServicesDep,
    q: str | None = Query(None, max_length=120, description="part of the email or the name"),
    role: Literal["person", "family"] | None = None,
    limit: int = Query(50, ge=1, le=200),
    offset: int = Query(0, ge=0),
) -> dict[str, Any]:
    now = datetime.now(UTC)
    where: list[Any] = []
    if q and q.strip():
        like = f"%{q.strip().lower()}%"
        where.append(or_(func.lower(User.email).like(like), func.lower(User.name).like(like)))
    if role:
        where.append(User.role == role)
    async with services.db.session() as s:
        total = (await s.execute(select(func.count()).select_from(User).where(*where))).scalar_one()
        rows = (
            await s.execute(
                select(User, Subscription)
                .outerjoin(Subscription, Subscription.person_user_id == User.id)
                .where(*where)
                .order_by(User.created_at.desc())
                .limit(limit)
                .offset(offset)
            )
        ).all()
        ids = [u.id for u, _sub in rows]
        phones: dict[uuid.UUID, tuple[int, datetime | None]] = {}
        if ids:
            for user_id, count, seen in (
                await s.execute(
                    select(
                        Device.user_id,
                        func.count().filter(Device.revoked_at.is_(None)),
                        func.max(Device.last_seen_at),
                    )
                    .where(Device.user_id.in_(ids))
                    .group_by(Device.user_id)
                )
            ).all():
                phones[user_id] = (int(count), seen)
    return {
        "total": int(total),
        "items": [
            {
                "id": str(u.id),
                "email": u.email,
                "name": u.name,
                "role": u.role,
                "created_at": iso(u.created_at),
                "last_login_at": iso(u.last_login_at),
                "last_seen_at": iso(phones.get(u.id, (0, None))[1]),
                "disabled": u.disabled_at is not None,
                "devices": phones.get(u.id, (0, None))[0],
                "plan_state": _plan_state(sub, now) if u.role == "person" else None,
                "plan": _plan_json(sub, now),
            }
            for u, sub in rows
        ],
    }


@router.get("/users/{user_id}")
async def user_detail(user_id: uuid.UUID, _: Admin, services: ServicesDep) -> dict[str, Any]:
    return await _detail(services, user_id)


async def _detail(services: Services, user_id: uuid.UUID) -> dict[str, Any]:
    now = datetime.now(UTC)
    async with services.db.session() as s:
        user = await _user(s, user_id)
        sub = (
            await s.execute(select(Subscription).where(Subscription.person_user_id == user_id))
        ).scalar_one_or_none()
        devices = (
            (
                await s.execute(
                    select(Device).where(Device.user_id == user_id).order_by(Device.created_at.desc())
                )
            )
            .scalars()
            .all()
        )
        status_rows = {
            str(r[0]): r
            for r in (
                await s.execute(
                    text(
                        "SELECT device_id, reported_at, battery_level, battery_state, camera_on, streaming,"
                        " network, app_version FROM device_status WHERE user_id = :u"
                    ),
                    {"u": user_id},
                )
            ).all()
        }
        cares_for = (
            await s.execute(
                select(User, CareLink.relationship, CareLink.created_at)
                .join(CareLink, CareLink.person_user_id == User.id)
                .where(CareLink.family_user_id == user_id)
            )
        ).all()
        cared_by = (
            await s.execute(
                select(User, CareLink.relationship, CareLink.created_at)
                .join(CareLink, CareLink.family_user_id == User.id)
                .where(CareLink.person_user_id == user_id)
            )
        ).all()
        paying_for = (
            await s.execute(
                select(User, Subscription)
                .join(Subscription, Subscription.person_user_id == User.id)
                .where(Subscription.payer_user_id == user_id)
            )
        ).all()

        async def count(model: Any, column: Any) -> int:
            return int(
                (
                    await s.execute(select(func.count()).select_from(model).where(column == user_id))
                ).scalar_one()
            )

        counts = {
            "frames": await count(Frame, Frame.user_id),
            "questions": await count(Question, Question.user_id),
            "door_alerts": await count(Alert, Alert.user_id),
            "danger_alerts": await count(DangerAlert, DangerAlert.person_user_id),
            "ai_calls": await count(AiUsage, AiUsage.user_id),
        }
        ai_cost = (
            await s.execute(
                select(func.coalesce(func.sum(AiUsage.cost_usd), 0)).where(AiUsage.user_id == user_id)
            )
        ).scalar_one()
        flags = (await s.execute(select(FeatureFlag).where(FeatureFlag.user_id == user_id))).scalars().all()
        audit = (
            (
                await s.execute(
                    select(AdminAudit)
                    .where(AdminAudit.target_user_id == user_id)
                    .order_by(AdminAudit.at.desc())
                    .limit(20)
                )
            )
            .scalars()
            .all()
        )

    def link(u: User, relationship: str | None, since: datetime) -> dict[str, Any]:
        return {
            "id": str(u.id),
            "email": u.email,
            "name": u.name,
            "role": u.role,
            "relationship": relationship,
            "since": iso(since),
        }

    def device_json(d: Device) -> dict[str, Any]:
        st = status_rows.get(str(d.id))
        return {
            "id": str(d.id),
            "name": d.name,
            "created_at": iso(d.created_at),
            "last_seen_at": iso(d.last_seen_at),
            "revoked_at": iso(d.revoked_at),
            "live": d.revoked_at is None
            and any(t is not None and now - t < LIVE_WITHIN for t in (d.last_seen_at, st[1] if st else None)),
            "status": (
                {
                    "reported_at": iso(st[1]),
                    "battery_level": st[2],
                    "battery_state": st[3],
                    "camera_on": st[4],
                    "streaming": st[5],
                    "network": st[6],
                    "app_version": st[7],
                }
                if st
                else None
            ),
        }

    return {
        "user": {
            "id": str(user.id),
            "email": user.email,
            "name": user.name,
            "role": user.role,
            "sign_in": _sign_in(user),
            "created_at": iso(user.created_at),
            "last_login_at": iso(user.last_login_at),
            "disabled": user.disabled_at is not None,
            "disabled_at": iso(user.disabled_at),
        },
        "plan_state": _plan_state(sub, now) if user.role == "person" else None,
        "plan": _plan_json(sub, now),
        "devices": [device_json(d) for d in devices],
        "cares_for": [link(u, rel, since) for u, rel, since in cares_for],
        "cared_for_by": [link(u, rel, since) for u, rel, since in cared_by],
        "paying_for": [
            {"id": str(u.id), "email": u.email, "name": u.name, "plan": _plan_json(p, now)}
            for u, p in paying_for
        ],
        "counts": {**counts, "ai_cost_usd": float(ai_cost)},
        "features": [_flag_json(f) for f in flags],
        "audit": [_audit_json(a) for a in audit],
    }


class PlanBody(BaseModel):
    action: Literal["extend_trial", "end_trial", "cancel", "reactivate"]
    days: Literal[7, 30] | None = Field(None, description="extend_trial: 7 or 30 days")


@router.post("/users/{user_id}/plan")
async def change_plan(user_id: uuid.UUID, body: PlanBody, _: Admin, services: ServicesDep) -> dict[str, Any]:
    """The person's demo plan: extend the trial (+7/+30 days from its end, or from now if it ended),
    end the trial now, cancel (the phone stops at once), reactivate (a paid month from now)."""
    now = datetime.now(UTC)
    async with services.db.session() as s:
        user = await _user(s, user_id)
        if user.role != "person":
            raise HTTPException(
                status.HTTP_409_CONFLICT, "plans belong to the person, not the family account"
            )
        sub = (
            await s.execute(select(Subscription).where(Subscription.person_user_id == user_id))
        ).scalar_one_or_none()
        before = _plan_json(sub, now)
        if body.action == "extend_trial":
            days = body.days or TRIAL_DAYS
            if sub is None:
                sub = Subscription(
                    person_user_id=user_id,
                    status="trialing",
                    plan=PLAN,
                    price_cents=PRICE_CENTS,
                    demo=True,
                    created_at=now,
                )
                s.add(sub)
                start = now
            else:
                if sub.status == "active" and subscription_allows_use(sub, now):
                    raise HTTPException(status.HTTP_409_CONFLICT, "the plan is a paid month, not a trial")
                # From the end of what the person already has (a trial, or paid days left on a
                # canceled plan), never earlier: extending must not shorten anything.
                current = (
                    (sub.trial_ends_at or sub.current_period_end)
                    if sub.status == "trialing"
                    else sub.current_period_end
                )
                start = max(now, current) if current is not None else now
            sub.status = "trialing"
            sub.trial_ends_at = sub.current_period_end = start + timedelta(days=days)
            sub.canceled_at = None
        elif sub is None:
            raise HTTPException(status.HTTP_409_CONFLICT, "this person has no plan yet")
        elif body.action == "end_trial":
            if sub.status != "trialing":
                raise HTTPException(status.HTTP_409_CONFLICT, "the plan is not a trial")
            sub.trial_ends_at = sub.current_period_end = now
        elif body.action == "cancel":
            sub.status = "canceled"
            sub.canceled_at = now
            sub.current_period_end = now
            if sub.trial_ends_at is not None and sub.trial_ends_at > now:
                sub.trial_ends_at = now
        else:  # reactivate: a paid month (demo) from now
            sub.status = "active"
            sub.canceled_at = None
            sub.current_period_end = now + timedelta(days=30)
        await s.flush()
        await s.refresh(sub)
        await _audit(
            s,
            f"plan.{body.action}",
            target=user,
            details={
                "days": body.days,
                "from": before and {k: before[k] for k in ("status", "trial_ends_at", "current_period_end")},
                "to": {
                    "status": sub.status,
                    "trial_ends_at": iso(sub.trial_ends_at),
                    "current_period_end": iso(sub.current_period_end),
                },
            },
        )
    return await _detail(services, user_id)


class DisableBody(BaseModel):
    disabled: bool


@router.patch("/users/{user_id}")
async def set_disabled(
    user_id: uuid.UUID, body: DisableBody, _: Admin, services: ServicesDep
) -> dict[str, Any]:
    """Disable (every phone signed out, sign-ins refused, 403 on every phone route) or enable."""
    try:
        user, signed_out = await services.accounts.set_disabled(user_id, body.disabled)
    except AccountError as exc:
        raise HTTPException(exc.status, exc.detail) from exc
    await remove_phones(services.settings, user_id, signed_out)
    await _audit_now(
        services,
        "account.disable" if body.disabled else "account.enable",
        target=user,
        details={"phones_signed_out": len(signed_out)},
    )
    return await _detail(services, user_id)


def _new_password() -> str:
    """12 easy-to-read characters in groups of four (no 0/O, 1/l/I)."""
    alphabet = "abcdefghjkmnpqrstuvwxyz23456789"
    raw = "".join(secrets.choice(alphabet) for _ in range(12))
    return f"{raw[:4]}-{raw[4:8]}-{raw[8:]}"


@router.post("/users/{user_id}/password")
async def reset_password(user_id: uuid.UUID, _: Admin, services: ServicesDep) -> dict[str, Any]:
    """A new random password, returned ONCE (never stored in clear or logged); every phone signs out."""
    password = _new_password()
    try:
        user = await services.accounts.get(user_id)
        signed_out = await services.accounts.set_password(user_id, password)
    except AccountError as exc:
        raise HTTPException(exc.status, exc.detail) from exc
    await remove_phones(services.settings, user_id, signed_out)
    await _audit_now(
        services, "account.password_reset", target=user, details={"phones_signed_out": len(signed_out)}
    )
    return {"password": password, "phones_signed_out": len(signed_out)}


@router.post("/users/{user_id}/signout")
async def sign_out_everywhere(user_id: uuid.UUID, _: Admin, services: ServicesDep) -> dict[str, Any]:
    try:
        user = await services.accounts.get(user_id)
    except AccountError as exc:
        raise HTTPException(exc.status, exc.detail) from exc
    signed_out = await services.accounts.sign_out_everywhere(user_id)
    await remove_phones(services.settings, user_id, signed_out)
    await _audit_now(
        services, "account.signout_all", target=user, details={"phones_signed_out": len(signed_out)}
    )
    return {"phones_signed_out": len(signed_out)}


@router.delete("/users/{user_id}", status_code=status.HTTP_204_NO_CONTENT)
async def delete_user(
    user_id: uuid.UUID,
    _: Admin,
    services: ServicesDep,
    confirm: str = Query(..., max_length=254, description="the account's email (or 'delete' if it has none)"),
) -> Response:
    """Delete the account and everything from it: frames (rows, Qdrant vectors, stored images),
    danger-alert snapshots, then the row (questions, alerts, phones, plan, care links, family-panel
    data and feature switches go with it). The same deletion as "Delete my account" on the phone."""
    try:
        user = await services.accounts.get(user_id)
    except AccountError as exc:
        raise HTTPException(exc.status, exc.detail) from exc
    expected = (user.email or "delete").lower()
    if confirm.strip().lower() != expected:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_CONTENT, "type the account's email to confirm")
    try:
        frames, phones = await services.accounts.delete(user_id)
    except AccountError as exc:
        raise HTTPException(exc.status, exc.detail) from exc
    await remove_phones(services.settings, user_id, phones)
    await _audit_now(
        services,
        "account.delete",
        target_email=user.email,
        details={
            "user_id": str(user_id),
            "role": user.role,
            "frames": frames,
            "phones_signed_out": len(phones),
        },
    )
    return Response(status_code=status.HTTP_204_NO_CONTENT)


# ---------------------------------------------------------------------- AI cost + health
def _month_start(now: datetime) -> datetime:
    return now.replace(day=1, hour=0, minute=0, second=0, microsecond=0)


@router.get("/usage")
async def usage(_: Admin, services: ServicesDep) -> dict[str, Any]:
    now = datetime.now(UTC)
    today = now.replace(hour=0, minute=0, second=0, microsecond=0)
    week = now - timedelta(days=7)
    month = _month_start(now)
    since = today - timedelta(days=DAYS - 1)
    window_start = min(month, since, week)
    async with services.db.session() as s:
        cost = func.coalesce(func.sum(AiUsage.cost_usd), 0)

        def cost_since(start: datetime) -> Any:
            return func.coalesce(func.sum(AiUsage.cost_usd).filter(AiUsage.at >= start), 0)

        rows = (
            await s.execute(
                select(
                    AiUsage.provider,
                    AiUsage.purpose,
                    cost_since(today),
                    cost_since(week),
                    cost_since(month),
                    func.count().filter(AiUsage.at >= today),
                    func.count().filter(AiUsage.at >= week),
                    func.count().filter(AiUsage.at >= month),
                    func.count().filter(AiUsage.at >= week, AiUsage.ok.is_(False)),
                )
                .where(AiUsage.at >= window_start)
                .group_by(AiUsage.provider, AiUsage.purpose)
            )
        ).all()
        usage_day = _utc_day(AiUsage.at)
        daily = (
            await s.execute(
                select(usage_day, AiUsage.provider, cost)
                .where(AiUsage.at >= since)
                .group_by(usage_day, AiUsage.provider)
            )
        ).all()
        latency = (
            await s.execute(
                select(
                    AiUsage.provider,
                    AiUsage.purpose,
                    func.percentile_cont(0.5).within_group(AiUsage.latency_ms),
                    func.percentile_cont(0.9).within_group(AiUsage.latency_ms),
                    func.count(),
                )
                .where(AiUsage.at >= week, AiUsage.latency_ms.is_not(None), AiUsage.ok.is_(True))
                .group_by(AiUsage.provider, AiUsage.purpose)
            )
        ).all()
        characters = (
            await s.execute(
                select(func.coalesce(func.sum(AiUsage.characters), 0)).where(
                    AiUsage.provider == "elevenlabs", AiUsage.at >= month, AiUsage.ok.is_(True)
                )
            )
        ).scalar_one()
        answers_week: int = (
            await s.execute(
                select(func.count()).where(
                    Question.asked_at >= week, Question.said_not_sure.is_(False), Question.error.is_(None)
                )
            )
        ).scalar_one()
        questions_week: int = (
            await s.execute(select(func.count()).where(Question.asked_at >= week))
        ).scalar_one()
        tokens = (
            await s.execute(
                select(
                    func.coalesce(func.sum(AiUsage.input_tokens), 0),
                    func.coalesce(func.sum(AiUsage.output_tokens), 0),
                ).where(AiUsage.provider == "anthropic", AiUsage.at >= month)
            )
        ).one()

    def money(value: Any) -> float:
        return round(float(value or 0), 6)

    by_purpose: list[dict[str, Any]] = [
        {
            "provider": provider,
            "purpose": purpose,
            "today_usd": money(t),
            "week_usd": money(w),
            "month_usd": money(m),
            "calls_today": int(ct),
            "calls_week": int(cw),
            "calls_month": int(cm),
            "failed_week": int(fw),
        }
        for provider, purpose, t, w, m, ct, cw, cm, fw in rows
    ]
    totals: dict[str, dict[str, float]] = {}
    for row in by_purpose:
        p = totals.setdefault(row["provider"], {"today_usd": 0.0, "week_usd": 0.0, "month_usd": 0.0})
        for k in ("today_usd", "week_usd", "month_usd"):
            p[k] = round(p[k] + row[k], 6)
    all_total = {
        k: round(sum(p[k] for p in totals.values()), 6) for k in ("today_usd", "week_usd", "month_usd")
    }
    answer_week = sum(r["week_usd"] for r in by_purpose if r["provider"] == "anthropic")
    week_all = all_total["week_usd"]
    days_map: dict[str, dict[str, float]] = {}
    for day, provider, value in daily:
        days_map.setdefault(day.isoformat(), {})[provider] = money(value)
    limit = services.settings.elevenlabs_monthly_characters
    used = int(characters or 0)
    share = used / limit if limit else 0.0
    return {
        "generated_at": iso(now),
        "month_start": iso(month),
        "totals": all_total,
        "by_provider": [{"provider": k, **v} for k, v in sorted(totals.items())],
        "by_purpose": sorted(by_purpose, key=lambda r: -r["month_usd"]),
        "daily": [
            {"day": d, **{p: days_map.get(d, {}).get(p, 0.0) for p in ("anthropic", "elevenlabs", "gemini")}}
            for d in _days(now)
        ],
        "per_question": {
            "questions_week": questions_week,
            "answers_week": answers_week,
            "claude_usd_per_answer": round(answer_week / answers_week, 6) if answers_week else None,
            "all_usd_per_question": round(week_all / questions_week, 6) if questions_week else None,
        },
        "claude_tokens_month": {"input": int(tokens[0] or 0), "output": int(tokens[1] or 0)},
        "elevenlabs": {
            "characters_month": used,
            "monthly_limit": limit,
            "share": round(share, 4),
            "warning": share >= 0.8,
            "over": used >= limit if limit else False,
            "plan": "free",
            "note": "counted by our server (the API key cannot read the account's usage)",
        },
        "latency": [
            {
                "provider": provider,
                "purpose": purpose,
                "p50_ms": round(p50) if p50 is not None else None,
                "p90_ms": round(p90) if p90 is not None else None,
                "calls": int(n),
            }
            for provider, purpose, p50, p90, n in latency
        ],
        "prices": services.settings.ai_prices,
    }


@router.get("/health")
async def health(_: Admin, services: ServicesDep) -> dict[str, Any]:
    now = datetime.now(UTC)
    checks = {
        "db": await services.db.ping(),
        "qdrant": await services.vectors.ping() if services.vectors is not None else True,
        "storage": await services.images.ping(),
        "bus": await services.bus.ping(),
    }
    async with services.db.session() as s:
        beats = (await s.execute(select(Heartbeat).order_by(Heartbeat.name))).scalars().all()
        db_size = (await s.execute(select(func.pg_database_size(func.current_database())))).scalar_one()
        frames, oldest = (await s.execute(select(func.count(), func.min(Frame.captured_at)))).one()
    try:
        disk = shutil.disk_usage(services.settings.data_dir if services.settings.data_dir.exists() else "/")
        disk_json: dict[str, Any] | None = {
            "total_bytes": disk.total,
            "used_bytes": disk.used,
            "free_bytes": disk.free,
            "free_share": round(disk.free / disk.total, 4) if disk.total else None,
        }
    except OSError:
        disk_json = None
    try:
        load: list[float] | None = [round(x, 2) for x in os.getloadavg()]
    except OSError:
        load = None
    return {
        "generated_at": iso(now),
        "api": {"status": "ok" if all(checks.values()) else "degraded", "checks": checks},
        "embedder": services.embedder is not None,
        "services": [
            {
                "name": b.name,
                "last_seen_at": iso(b.last_seen_at),
                "age_seconds": round((now - b.last_seen_at).total_seconds(), 1),
                "up": now - b.last_seen_at < HEARTBEAT_STALE,
                "info": b.info,
            }
            for b in beats
        ],
        "disk": disk_json,
        "load": load,
        "cpus": os.cpu_count(),
        "db_size_bytes": int(db_size),
        "frames_stored": int(frames),
        "oldest_frame_at": iso(oldest),
        "retention_seconds": services.settings.retention_seconds,
    }


# ---------------------------------------------------------------------- feature switches
def _flag_json(f: FeatureFlag) -> dict[str, Any]:
    return {
        "key": f.key,
        "user_id": str(f.user_id) if f.user_id else None,
        "enabled": f.enabled,
        "state": "allowed" if f.enabled else "off",
        "note": f.note,
        "updated_by": f.updated_by,
        "updated_at": iso(f.updated_at),
    }


@router.get("/features")
async def list_features(_: Admin, services: ServicesDep) -> dict[str, Any]:
    async with services.db.session() as s:
        rows = (
            await s.execute(
                select(FeatureFlag, User.email, User.name)
                .outerjoin(User, User.id == FeatureFlag.user_id)
                .order_by(FeatureFlag.updated_at.desc())
            )
        ).all()
        history = (
            (
                await s.execute(
                    select(AdminAudit)
                    .where(AdminAudit.action.like("feature.%"))
                    .order_by(AdminAudit.at.desc())
                    .limit(30)
                )
            )
            .scalars()
            .all()
        )
    everyone = {f.key: _flag_json(f) for f, _e, _n in rows if f.user_id is None}
    return {
        "features": FEATURES,
        "everyone": everyone,
        "accounts": [{**_flag_json(f), "email": email, "name": name} for f, email, name in rows if f.user_id],
        "history": [_audit_json(a) for a in history],
    }


class FeatureBody(BaseModel):
    user_id: uuid.UUID | None = Field(None, description="one account, or null for everyone")
    state: Literal["default", "off", "allowed"]
    note: str | None = Field(None, max_length=200)


@router.post("/features/{key}")
async def set_feature(key: str, body: FeatureBody, _: Admin, services: ServicesDep) -> dict[str, Any]:
    """default = no switch row (the phone decides, or the everyone-row for an account);
    off = forced off on the phone; allowed = the phone's own switch decides (overrides an
    everyone-row "off" for one account)."""
    if key not in FEATURE_KEYS:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "no such feature")
    now = datetime.now(UTC)
    async with services.db.session() as s:
        target = await _user(s, body.user_id) if body.user_id else None
        match = and_(
            FeatureFlag.key == key,
            FeatureFlag.user_id == body.user_id if body.user_id else FeatureFlag.user_id.is_(None),
        )
        old = (await s.execute(select(FeatureFlag).where(match))).scalar_one_or_none()
        before = "default" if old is None else ("allowed" if old.enabled else "off")
        if body.state == "default":
            if old is not None:
                await s.delete(old)
        else:
            stmt = pg_insert(FeatureFlag).values(
                id=uuid.uuid4(),
                key=key,
                user_id=body.user_id,
                enabled=body.state == "allowed",
                note=body.note,
                updated_by=ACTOR,
                updated_at=now,
            )
            stmt = stmt.on_conflict_do_update(
                constraint="uq_feature_flags_key_user",
                set_={
                    "enabled": stmt.excluded.enabled,
                    "note": stmt.excluded.note,
                    "updated_by": stmt.excluded.updated_by,
                    "updated_at": stmt.excluded.updated_at,
                },
            )
            await s.execute(stmt)
        if before != body.state:
            await _audit(
                s,
                "feature.set",
                target=target,
                details={
                    "key": key,
                    "scope": "account" if target else "everyone",
                    "from": before,
                    "to": body.state,
                    "note": body.note,
                },
            )
    return await list_features(_, services)


# ---------------------------------------------------------------------- audit log
def _audit_json(a: AdminAudit) -> dict[str, Any]:
    return {
        "id": a.id,
        "at": iso(a.at),
        "actor": a.actor,
        "action": a.action,
        "target_user_id": str(a.target_user_id) if a.target_user_id else None,
        "target_email": a.target_email,
        "details": a.details,
    }


@router.get("/audit")
async def audit_log(
    _: Admin,
    services: ServicesDep,
    action: str | None = Query(None, max_length=48, description="exact action, or a prefix ending in '.'"),
    user: str | None = Query(None, max_length=254, description="an account id, or part of its email"),
    limit: int = Query(50, ge=1, le=200),
    before_id: int | None = Query(None, ge=1, description="older than this row (paging)"),
) -> dict[str, Any]:
    where: list[Any] = []
    if action:
        where.append(
            AdminAudit.action.like(f"{action}%") if action.endswith(".") else AdminAudit.action == action
        )
    if user and user.strip():
        try:
            where.append(AdminAudit.target_user_id == uuid.UUID(user.strip()))
        except ValueError:
            where.append(func.lower(AdminAudit.target_email).like(f"%{user.strip().lower()}%"))
    if before_id:
        where.append(AdminAudit.id < before_id)
    async with services.db.session() as s:
        rows = (
            (await s.execute(select(AdminAudit).where(*where).order_by(AdminAudit.id.desc()).limit(limit)))
            .scalars()
            .all()
        )
        actions = (
            (await s.execute(select(AdminAudit.action).distinct().order_by(AdminAudit.action)))
            .scalars()
            .all()
        )
    return {
        "items": [_audit_json(a) for a in rows],
        "actions": list(actions),
        "next_before_id": rows[-1].id if len(rows) == limit else None,
    }
