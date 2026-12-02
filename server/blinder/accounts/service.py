"""Account operations used by the API: sign up, sign in (email or Apple), sign out, reset a
password, disable, delete. Problems are raised as AccountError(status, message), which the
API returns as is.

Each sign-in creates a "device" row for that phone with a random token (only its SHA-256
hash is stored), exactly like pairing used to, so every other route keeps working the same.

Deleting an account removes everything that came from it, from all three stores, in the
same order as the retention job: Qdrant vectors -> MinIO images -> PostgreSQL rows.
"""

from __future__ import annotations

import asyncio
import uuid
from dataclasses import dataclass
from datetime import UTC, datetime
from typing import TYPE_CHECKING

from sqlalchemy import delete, select, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.ext.asyncio import AsyncSession

from blinder.accounts.apple import AppleIdentity
from blinder.accounts.passwords import burn_time, hash_password, verify_password
from blinder.api.security import hash_token, new_device_token
from blinder.bus import FRAMES_DELETED, Bus
from blinder.config import Settings
from blinder.db.models import Device, Frame, User
from blinder.db.session import Database
from blinder.logs import get_logger
from blinder.storage.images import DANGER_PREFIX, ImageStore

if TYPE_CHECKING:  # qdrant_client stays unimported in cloud mode
    from blinder.storage.vectors import VectorStore

log = get_logger(__name__)

BATCH = 500

# Spoken by VoiceOver when Apple's email already belongs to an account made with a password.
APPLE_EMAIL_TAKEN = (
    "An account with this email already exists. Sign in with your email and password instead. "
    "If a family member set up Blinder for you on the website, they chose that password."
)


class AccountError(Exception):
    def __init__(self, status: int, detail: str) -> None:
        super().__init__(detail)
        self.status = status
        self.detail = detail


@dataclass(frozen=True)
class SignedIn:
    token: str  # the new phone's token (shown once; only its hash is stored)
    user: User
    created: bool = False  # a new account was made


def can_use(user: User) -> bool:
    """May this account use Blinder right now? The one place payments will plug in later
    (for example `and user.plan != "expired"`). Today: every account that is not disabled."""
    return user.disabled_at is None


def image_prefix(user_id: uuid.UUID) -> str:
    """Every image of an account lives under this MinIO prefix (see IngestService)."""
    return f"u-{user_id}/"


class AccountService:
    def __init__(
        self, settings: Settings, db: Database, images: ImageStore, vectors: VectorStore | None, bus: Bus
    ) -> None:
        self.settings = settings
        self.db = db
        self.images = images
        self.vectors = vectors
        self.bus = bus

    # ------------------------------------------------------------------ signing up and in
    async def sign_up(self, email: str, password: str, name: str | None, device_name: str) -> SignedIn:
        password_hash = await asyncio.to_thread(hash_password, password)
        now = datetime.now(UTC)
        user = User(
            id=uuid.uuid4(),
            email=email,
            password_hash=password_hash,
            name=name,
            plan="free",
            created_at=now,
            last_login_at=now,
        )
        try:
            async with self.db.session() as s:
                s.add(user)
                await s.flush()  # a taken email fails here, before the phone gets a token
                token = self._add_device(s, user.id, device_name, now)
        except IntegrityError as exc:
            raise AccountError(409, "an account with this email already exists") from exc
        log.info("account.signed_up", user_id=str(user.id), method="password")
        return SignedIn(token, user, created=True)

    async def sign_in(self, email: str, password: str, device_name: str) -> SignedIn:
        async with self.db.session() as s:
            user = (await s.execute(select(User).where(User.email == email))).scalar_one_or_none()
        if user is None:
            await asyncio.to_thread(burn_time, password)
            raise AccountError(401, "wrong email or password")
        if not await asyncio.to_thread(verify_password, password, user.password_hash):
            raise AccountError(401, "wrong email or password")
        self._check_can_use(user)
        return await self._signed_in(user, device_name, method="password")

    async def sign_in_with_apple(self, apple: AppleIdentity, name: str | None, device_name: str) -> SignedIn:
        try:
            user, created = await self._find_or_create_apple_user(apple, name)
        except IntegrityError:
            # Two sign-ins of the same new person at the same moment: the other one created it.
            user, created = await self._find_or_create_apple_user(apple, name)
        self._check_can_use(user)
        if created:
            log.info("account.signed_up", user_id=str(user.id), method="apple")
        signed_in = await self._signed_in(user, device_name, method="apple")
        return SignedIn(signed_in.token, signed_in.user, created=created)

    async def _find_or_create_apple_user(self, apple: AppleIdentity, name: str | None) -> tuple[User, bool]:
        async with self.db.session() as s:
            user = (await s.execute(select(User).where(User.apple_sub == apple.sub))).scalar_one_or_none()
            if user is not None:
                if name and not user.name:
                    user.name = name
                return user, False
            holder = (
                (await s.execute(select(User).where(User.email == apple.email))).scalar_one_or_none()
                if apple.email
                else None
            )
            if holder is not None and holder.apple_sub is None:
                # Never link by email: none of our sign-ups prove that the email is theirs, so
                # whoever registered it first (on the phone or the family website) would get
                # this Apple ID's sign-ins. The person signs in with the email and password.
                log.warning("account.apple_email_taken", user_id=str(holder.id))
                raise AccountError(409, APPLE_EMAIL_TAKEN)
            email_taken = holder is not None  # by another Apple ID: a new account without the email
            user = User(
                id=uuid.uuid4(),
                email=None if email_taken else apple.email,
                apple_sub=apple.sub,
                name=name,
                plan="free",
                created_at=datetime.now(UTC),
            )
            s.add(user)
            return user, True

    async def _signed_in(self, user: User, device_name: str, method: str) -> SignedIn:
        now = datetime.now(UTC)
        async with self.db.session() as s:
            token = self._add_device(s, user.id, device_name, now)
            await s.execute(update(User).where(User.id == user.id).values(last_login_at=now))
        user.last_login_at = now
        log.info("account.signed_in", user_id=str(user.id), method=method)
        return SignedIn(token, user)

    @staticmethod
    def _add_device(s: AsyncSession, user_id: uuid.UUID, device_name: str, now: datetime) -> str:
        token = new_device_token()
        s.add(
            Device(
                id=uuid.uuid4(),
                user_id=user_id,
                name=device_name,
                token_hash=hash_token(token),
                created_at=now,
                last_seen_at=now,
            )
        )
        return token

    @staticmethod
    def _check_can_use(user: User) -> None:
        if not can_use(user):
            raise AccountError(403, "account disabled")
        if user.role != "person":
            # A family member's account is for the website; the phone is the blind person's.
            raise AccountError(403, "this is a family account: sign in on the website")

    # ------------------------------------------------------------------ reading
    async def get(self, user_id: uuid.UUID) -> User:
        async with self.db.session() as s:
            user = await s.get(User, user_id)
        if user is None:
            raise AccountError(404, "no such account")
        return user

    # ------------------------------------------------------------------ signing out
    async def sign_out_device(self, device_id: uuid.UUID) -> None:
        async with self.db.session() as s:
            await s.execute(
                update(Device)
                .where(Device.id == device_id, Device.revoked_at.is_(None))
                .values(revoked_at=datetime.now(UTC))
            )

    async def sign_out_everywhere(self, user_id: uuid.UUID) -> list[uuid.UUID]:
        """Every phone of the account stops working at once. Returns their ids."""
        async with self.db.session() as s:
            rows = await s.execute(
                update(Device)
                .where(Device.user_id == user_id, Device.revoked_at.is_(None))
                .values(revoked_at=datetime.now(UTC))
                .returning(Device.id)
            )
            return [row[0] for row in rows]

    # ------------------------------------------------------------------ admin changes
    async def set_password(self, user_id: uuid.UUID, password: str) -> list[uuid.UUID]:
        user = await self.get(user_id)
        if user.email is None:
            raise AccountError(409, "this account has no email to sign in with")
        password_hash = await asyncio.to_thread(hash_password, password)
        async with self.db.session() as s:
            await s.execute(update(User).where(User.id == user_id).values(password_hash=password_hash))
        return await self.sign_out_everywhere(user_id)

    async def set_disabled(self, user_id: uuid.UUID, disabled: bool) -> tuple[User, list[uuid.UUID]]:
        await self.get(user_id)
        async with self.db.session() as s:
            await s.execute(
                update(User)
                .where(User.id == user_id)
                .values(disabled_at=datetime.now(UTC) if disabled else None)
            )
        signed_out = await self.sign_out_everywhere(user_id) if disabled else []
        return await self.get(user_id), signed_out

    # ------------------------------------------------------------------ deleting
    async def delete(self, user_id: uuid.UUID) -> tuple[int, list[uuid.UUID]]:
        """Delete the account and everything from it. Returns (frames deleted, phones signed out)."""
        await self.get(user_id)
        phones = await self.sign_out_everywhere(user_id)  # nothing new arrives while we delete
        deleted = 0
        while True:
            async with self.db.session() as s:
                rows = (
                    await s.execute(
                        select(Frame.id, Frame.image_key).where(Frame.user_id == user_id).limit(BATCH)
                    )
                ).all()
            if not rows:
                break
            ids = [r.id for r in rows]
            if self.vectors is not None:
                await self.vectors.delete(ids)
            await self.images.delete_many([r.image_key for r in rows])
            async with self.db.session() as s:
                await s.execute(delete(Frame).where(Frame.id.in_(ids)))
            await self.bus.publish(FRAMES_DELETED, {"ids": [str(i) for i in ids]})
            deleted += len(ids)

        # Leftovers whose row was already gone (a frame deleted halfway through being stored)
        if self.vectors is not None:
            await self.vectors.delete_for_user(user_id)
        await self.images.delete_prefix(image_prefix(user_id))
        await self.images.delete_prefix(f"{DANGER_PREFIX}{user_id}/")  # danger-alert snapshots
        # The account row last: its questions, alerts, danger alerts and phones go with it (CASCADE)
        async with self.db.session() as s:
            await s.execute(delete(User).where(User.id == user_id))
        log.info("account.deleted", user_id=str(user_id), frames=deleted)
        return deleted, phones
