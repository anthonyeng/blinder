"""The website sign-up flow for family members (docs/API.md "Family").

A family member creates their own account (role "family"), then the account of the blind
person they help (role "person", signs in on the iPhone), linked by a care_link. They start
the plan through the demo checkout (never charges; only the card brand and last four digits
are kept) and fill the setup survey (person_profiles).
"""

from __future__ import annotations

import asyncio
import uuid
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from typing import Any

from sqlalchemy import func, select
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.exc import IntegrityError
from sqlalchemy.ext.asyncio import AsyncSession

from blinder.accounts.passwords import burn_time, hash_password, verify_password
from blinder.accounts.service import AccountError
from blinder.db.models import CareLink, Device, PersonProfile, Subscription, User
from blinder.db.session import Database
from blinder.logs import get_logger

log = get_logger(__name__)

TRIAL_DAYS = 7
PRICE_CENTS = 999
PLAN = "sighter_plus"


@dataclass
class Person:
    user: User
    relationship: str | None
    subscription: Subscription | None
    profile: PersonProfile | None
    devices: int
    last_seen_at: datetime | None


class FamilyService:
    def __init__(self, db: Database) -> None:
        self.db = db

    # ------------------------------------------------------------------ the family member
    async def register(self, name: str, email: str, password: str) -> User:
        password_hash = await asyncio.to_thread(hash_password, password)
        now = datetime.now(UTC)
        user = User(
            id=uuid.uuid4(),
            email=email,
            password_hash=password_hash,
            name=name,
            role="family",
            plan="free",
            created_at=now,
            last_login_at=now,
        )
        try:
            async with self.db.session() as s:
                s.add(user)
        except IntegrityError as exc:
            raise AccountError(409, "an account with this email already exists") from exc
        log.info("family.registered", user_id=str(user.id))
        return user

    async def sign_in(self, email: str, password: str) -> User:
        async with self.db.session() as s:
            user = (await s.execute(select(User).where(User.email == email))).scalar_one_or_none()
        if user is None:
            await asyncio.to_thread(burn_time, password)
            raise AccountError(401, "wrong email or password")
        if not await asyncio.to_thread(verify_password, password, user.password_hash):
            raise AccountError(401, "wrong email or password")
        if user.role != "family":
            raise AccountError(403, "this account signs in on the iPhone app")
        if user.disabled_at is not None:
            raise AccountError(403, "account disabled")
        async with self.db.session() as s:
            db_user = await s.get(User, user.id)
            assert db_user is not None
            db_user.last_login_at = datetime.now(UTC)
        return user

    async def get_family(self, user_id: uuid.UUID) -> User:
        async with self.db.session() as s:
            user = await s.get(User, user_id)
        if user is None or user.role != "family" or user.disabled_at is not None:
            raise AccountError(401, "sign in required")
        return user

    # ------------------------------------------------------------------ the people they help
    async def add_person(
        self, family_id: uuid.UUID, name: str, relationship: str | None, email: str, password: str
    ) -> User:
        password_hash = await asyncio.to_thread(hash_password, password)
        person = User(
            id=uuid.uuid4(),
            email=email,
            password_hash=password_hash,
            name=name,
            role="person",
            plan="free",
            created_at=datetime.now(UTC),
        )
        try:
            async with self.db.session() as s:
                s.add(person)
                await s.flush()
                s.add(CareLink(family_user_id=family_id, person_user_id=person.id, relationship=relationship))
                s.add(PersonProfile(person_user_id=person.id, preferred_name=name.split()[0]))
        except IntegrityError as exc:
            raise AccountError(409, "an account with this email already exists") from exc
        log.info("family.person_added", family_id=str(family_id), person_id=str(person.id))
        return person

    async def _check_link(self, family_id: uuid.UUID, person_id: uuid.UUID) -> None:
        # A disabled (or deleted) family account's session cookie stays valid until it expires:
        # check the account itself first, like every other family route does.
        await self.get_family(family_id)
        async with self.db.session() as s:
            link = await s.get(CareLink, (family_id, person_id))
        if link is None:
            raise AccountError(404, "no such person")

    async def people(self, family_id: uuid.UUID) -> list[Person]:
        async with self.db.session() as s:
            rows = (
                await s.execute(
                    select(User, CareLink.relationship, Subscription, PersonProfile)
                    .join(CareLink, CareLink.person_user_id == User.id)
                    .outerjoin(Subscription, Subscription.person_user_id == User.id)
                    .outerjoin(PersonProfile, PersonProfile.person_user_id == User.id)
                    .where(CareLink.family_user_id == family_id)
                    .order_by(CareLink.created_at)
                )
            ).all()
            ids = [row[0].id for row in rows]
            phones: dict[uuid.UUID, tuple[int, datetime | None]] = {}
            if ids:
                for user_id, count, last_seen in (
                    await s.execute(
                        select(Device.user_id, func.count(Device.id), func.max(Device.last_seen_at))
                        .where(Device.user_id.in_(ids), Device.revoked_at.is_(None))
                        .group_by(Device.user_id)
                    )
                ).all():
                    phones[user_id] = (count, last_seen)
        return [
            Person(user, rel, sub, prof, *phones.get(user.id, (0, None))) for user, rel, sub, prof in rows
        ]

    # ------------------------------------------------------------------ the plan
    async def checkout(
        self, family_id: uuid.UUID, person_id: uuid.UUID, card_brand: str, card_last4: str
    ) -> Subscription:
        """Demo checkout: starts the free trial with the card on file. Nothing is ever charged."""
        await self._check_link(family_id, person_id)
        now = datetime.now(UTC)
        async with self.db.session() as s:
            sub = (
                await s.execute(select(Subscription).where(Subscription.person_user_id == person_id))
            ).scalar_one_or_none()
            if sub is None:
                sub = Subscription(
                    person_user_id=person_id,
                    status="trialing",
                    trial_ends_at=now + timedelta(days=TRIAL_DAYS),
                    current_period_end=now + timedelta(days=TRIAL_DAYS),
                    created_at=now,
                )
                s.add(sub)
            elif sub.status == "canceled" or not subscription_allows_use(sub, now):
                # Coming back, or the trial / paid month has run out: no second trial.
                sub.status = "active"
                sub.canceled_at = None
                sub.current_period_end = now + timedelta(days=30)
            sub.payer_user_id = family_id
            sub.plan = PLAN
            sub.price_cents = PRICE_CENTS
            sub.card_brand = card_brand
            sub.card_last4 = card_last4
            sub.demo = True
            await s.flush()
            await s.refresh(sub)
        log.info("family.checkout", person_id=str(person_id), status=sub.status, demo=True)
        return sub

    async def cancel(self, family_id: uuid.UUID, person_id: uuid.UUID) -> Subscription:
        await self._check_link(family_id, person_id)
        async with self.db.session() as s:
            sub = (
                await s.execute(select(Subscription).where(Subscription.person_user_id == person_id))
            ).scalar_one_or_none()
            if sub is None:
                raise AccountError(404, "no plan to cancel")
            sub.status = "canceled"
            sub.canceled_at = datetime.now(UTC)
            await s.flush()
            await s.refresh(sub)
        return sub

    # ------------------------------------------------------------------ the survey
    async def save_profile(
        self, family_id: uuid.UUID, person_id: uuid.UUID, answers: dict[str, Any], complete: bool
    ) -> PersonProfile:
        await self._check_link(family_id, person_id)
        async with self.db.session() as s:
            profile = await s.get(PersonProfile, person_id)
            if profile is None:
                profile = PersonProfile(person_user_id=person_id)
                s.add(profile)
            for key, value in answers.items():
                setattr(profile, key, value)
            if complete and profile.completed_at is None:
                profile.completed_at = datetime.now(UTC)
            profile.updated_at = datetime.now(UTC)
            await s.flush()
            await s.refresh(profile)
        return profile


def subscription_allows_use(sub: Subscription | None, now: datetime) -> bool:
    """May the phone of the person with this plan be used right now?

    - trialing: until `trial_ends_at`;
    - active: until `current_period_end` (no end date: no end);
    - canceled: until the end of the period already paid, or of the trial;
    - anything else (past_due): no.

    `None` (no plan row yet) is allowed: the caller starts the automatic trial right away
    (`plan_for_phone`), so no account runs without an end date for long."""
    if sub is None:
        return True
    if sub.status == "trialing":
        end = sub.trial_ends_at or sub.current_period_end
        return end is not None and now < end
    if sub.status == "active":
        return sub.current_period_end is None or now < sub.current_period_end
    if sub.status == "canceled":
        end = sub.current_period_end or sub.trial_ends_at
        return end is not None and now < end
    return False


async def plan_for_phone(s: AsyncSession, person_id: uuid.UUID, now: datetime) -> Subscription:
    """The person's plan; the first time an account without one is seen (the phone's own "Create
    an account", accounts from before the family website), a TRIAL_DAYS free trial starts now.
    Safe when two requests race: the unique person_user_id keeps one row."""
    sub = (
        await s.execute(select(Subscription).where(Subscription.person_user_id == person_id))
    ).scalar_one_or_none()
    if sub is not None:
        return sub
    ends = now + timedelta(days=TRIAL_DAYS)
    started = await s.execute(
        pg_insert(Subscription)
        .values(
            id=uuid.uuid4(),
            person_user_id=person_id,
            status="trialing",
            plan=PLAN,
            price_cents=PRICE_CENTS,
            trial_ends_at=ends,
            current_period_end=ends,
            demo=True,
            created_at=now,
        )
        .on_conflict_do_nothing(index_elements=[Subscription.person_user_id])
        .returning(Subscription.id)
    )
    if started.first() is not None:
        log.info("plan.trial_started", person_id=str(person_id), trial_ends_at=ends.isoformat(), auto=True)
    return (
        await s.execute(
            select(Subscription)
            .where(Subscription.person_user_id == person_id)
            .execution_options(populate_existing=True)
        )
    ).scalar_one()
