"""One LiveKit room per person: names, who may be read, and following rooms as they appear.

Every account's phones publish into that account's own room, `person-<account id>` (the server
puts the room in the phone's token; the phone never picks it). A viewer's token names one room,
so a family member's browser can only ever join the room of the person they look after, and
receives only that person's video and data packets: isolation is enforced by the SFU, not by the
browser. docs/STREAMING.md, "One room per person".

The server's own readers (ingest, Claude live verifier, HLS bridge) join each person room that
has a phone publishing in it (RoomFollower: RoomService.ListRooms every POLL_SECONDS), as hidden,
subscribe-only participants, and leave once no phone has been in it for LEAVE_AFTER_SECONDS, so
LiveKit can close the empty room.
"""

from __future__ import annotations

import asyncio
import contextlib
import time
import uuid
from collections.abc import Awaitable, Callable
from datetime import UTC, datetime, timedelta
from typing import Any

from sqlalchemy import select

from blinder.accounts.service import can_use
from blinder.config import Settings
from blinder.db.models import Device, Subscription, User
from blinder.db.session import Database
from blinder.family.service import subscription_allows_use
from blinder.logs import get_logger

log = get_logger(__name__)

ROOM_PREFIX = "person-"
PHONE_PREFIX = "phone-"
POLL_SECONDS = 1.0  # how soon a reader joins a room after its phone starts publishing
LEAVE_AFTER_SECONDS = 15.0  # no phone in the room this long: the reader leaves (phones rejoin after a blip)


def person_room(user_id: uuid.UUID) -> str:
    """The LiveKit room of one account (a person): its phones publish here, its viewers watch here."""
    return f"{ROOM_PREFIX}{user_id}"


def room_account(room: str) -> uuid.UUID | None:
    """The account a person room belongs to; None for any other room name."""
    if not room.startswith(ROOM_PREFIX):
        return None
    try:
        return uuid.UUID(room.removeprefix(ROOM_PREFIX))
    except ValueError:
        return None


def phone_device(identity: str) -> uuid.UUID | None:
    if not identity.startswith(PHONE_PREFIX):
        return None
    try:
        return uuid.UUID(identity.removeprefix(PHONE_PREFIX))
    except ValueError:
        return None


async def phone_account(
    db: Database | None, identity: str, room: str | None = None
) -> tuple[uuid.UUID, uuid.UUID] | None:
    """(device id, account id) when `identity` is a phone that may be read right now: signed in
    (not revoked), its account not disabled (can_use) and its plan not ended
    (subscription_allows_use, the same rule as the phone's 402). With `room`, the phone must also
    belong to that room's account, so a phone found in someone else's room is never recorded.
    None otherwise."""
    device_id = phone_device(identity)
    if db is None or device_id is None:
        return None
    owner = room_account(room) if room is not None else None
    if room is not None and owner is None:
        return None
    async with db.session() as s:
        row = (
            await s.execute(
                select(User, Subscription)
                .join(Device, Device.user_id == User.id)
                .outerjoin(Subscription, Subscription.person_user_id == User.id)
                .where(Device.id == device_id, Device.revoked_at.is_(None))
            )
        ).first()
    if row is None:
        return None
    user, plan = row
    if owner is not None and user.id != owner:
        return None
    if not can_use(user) or not subscription_allows_use(plan, datetime.now(UTC)):
        return None
    return device_id, user.id


def reader_token(
    settings: Settings, identity: str, name: str, room: str, *, publish_data: bool = False
) -> str:
    """A hidden, subscribe-only token for one person room (ingest, verifier, HLS bridge)."""
    from livekit import api

    return (
        api.AccessToken(settings.livekit_api_key, settings.livekit_api_secret.get_secret_value())
        .with_identity(identity)
        .with_name(name)
        .with_grants(
            api.VideoGrants(
                room_join=True,
                room=room,
                can_subscribe=True,
                can_publish=False,
                can_publish_data=publish_data,
                hidden=True,
            )
        )
        .with_ttl(timedelta(hours=24))
        .to_jwt()
    )


def http_url(ws_url: str) -> str:
    return ws_url.replace("wss://", "https://", 1).replace("ws://", "http://", 1)


class PhonePresence:
    """Is any phone in this room? Fed by the room's participant events; `gone_for` says how long
    the room has had no phone (0 while one is there)."""

    def __init__(self) -> None:
        self._phones: set[str] = set()
        self.seen: set[str] = set()  # every phone that was in the room during this session
        self._empty_since: float | None = time.monotonic()

    def joined(self, identity: str) -> None:
        if identity.startswith(PHONE_PREFIX):
            self._phones.add(identity)
            self.seen.add(identity)
            self._empty_since = None

    def left(self, identity: str) -> None:
        self._phones.discard(identity)
        if not self._phones and self._empty_since is None:
            self._empty_since = time.monotonic()

    def gone_for(self) -> float:
        return 0.0 if self._empty_since is None else time.monotonic() - self._empty_since

    def watch(self, room: Any) -> None:
        """Follow `room` (a livekit rtc.Room, before connect)."""
        room.on("participant_connected", lambda p: self.joined(p.identity))
        room.on("participant_disconnected", lambda p: self.left(p.identity))

    def seed(self, room: Any) -> None:
        """The participants already in the room when we joined."""
        for p in room.remote_participants.values():
            self.joined(p.identity)


async def stay_while_phones(room: Any, presence: PhonePresence, disconnected: asyncio.Event) -> None:
    """Wait until the room drops us, or until no phone has been in it for LEAVE_AFTER_SECONDS."""
    presence.seed(room)
    while not disconnected.is_set():
        if presence.gone_for() >= LEAVE_AFTER_SECONDS:
            log.info("rooms.leaving_empty_room", room=getattr(room, "name", None))
            return
        with contextlib.suppress(TimeoutError):
            await asyncio.wait_for(disconnected.wait(), timeout=1.0)


Session = Callable[[str], Awaitable[None]]


class RoomFollower:
    """Runs `session(room)` for every person room that has a phone publishing in it.

    Every POLL_SECONDS: RoomService.ListRooms for the rooms, then ListParticipants for each person
    room without a running session (ListRooms' own publisher count lags by ~5 s; the participant
    list is current and includes hidden participants). A session joins its room and returns when
    the room drops it or has had no phone for LEAVE_AFTER_SECONDS; it is started again (with a
    back-off after errors) while a phone still publishes there. Sessions of rooms LiveKit has
    closed are cancelled."""

    def __init__(self, settings: Settings, session: Session, name: str) -> None:
        self.settings = settings
        self.session = session
        self.name = name
        self.tasks: dict[str, asyncio.Task[None]] = {}
        self._retry_at: dict[str, float] = {}
        self._backoff: dict[str, float] = {}

    def _api(self) -> Any:
        from livekit import api

        return api.LiveKitAPI(
            http_url(self.settings.livekit_url),
            self.settings.livekit_api_key,
            self.settings.livekit_api_secret.get_secret_value(),
        )

    def _running(self, room: str) -> bool:
        task = self.tasks.get(room)
        return task is not None and not task.done()

    async def poll(self) -> tuple[set[str], set[str]]:
        """(every person room, the person rooms with a phone publishing or a session running)."""
        from livekit import api

        lk = self._api()
        try:
            rooms = (await lk.room.list_rooms(api.ListRoomsRequest())).rooms
            listed = {r.name for r in rooms if room_account(r.name) is not None}
            publishing: set[str] = set()
            for name in listed:
                if self._running(name):
                    publishing.add(name)
                    continue
                request = api.ListParticipantsRequest(room=name)
                people = (await lk.room.list_participants(request)).participants
                if any(p.identity.startswith(PHONE_PREFIX) and len(p.tracks) > 0 for p in people):
                    publishing.add(name)
            return listed, publishing
        finally:
            await lk.aclose()

    async def run(self) -> None:
        log.info("rooms.following", reader=self.name, poll_seconds=POLL_SECONDS)
        failures = 0
        try:
            while True:
                try:
                    listed, publishing = await self.poll()
                    failures = 0
                except asyncio.CancelledError:
                    raise
                except Exception as exc:  # LiveKit down or restarting: keep what runs, try again
                    failures += 1
                    if failures in (1, 30) or failures % 300 == 0:
                        log.warning("rooms.list_failed", reader=self.name, reason=str(exc)[:160])
                    await asyncio.sleep(min(10.0, POLL_SECONDS * failures))
                    continue
                self.sync(listed, publishing)
                await asyncio.sleep(POLL_SECONDS)
        finally:
            for task in self.tasks.values():
                task.cancel()

    def sync(self, listed: set[str], publishing: set[str]) -> None:
        """Start sessions for person rooms with a phone publishing; cancel those of closed rooms."""
        now = time.monotonic()
        for name in list(self.tasks):
            if name not in listed:
                self.tasks.pop(name).cancel()
                self._backoff.pop(name, None)
        for name in publishing & listed:
            if room_account(name) is None or self._running(name) or now < self._retry_at.get(name, 0.0):
                continue
            self.tasks[name] = asyncio.get_running_loop().create_task(self._guarded(name))

    async def _guarded(self, room: str) -> None:
        try:
            await self.session(room)
            self._backoff.pop(room, None)
        except asyncio.CancelledError:
            raise
        except Exception:
            delay = min(30.0, self._backoff.get(room, 0.5) * 2)
            self._backoff[room] = delay
            self._retry_at[room] = time.monotonic() + delay
            log.exception("rooms.session_failed", reader=self.name, room=room, retry_in=delay)
