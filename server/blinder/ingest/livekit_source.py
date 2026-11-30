"""Pull the phones' live video from LiveKit (WebRTC) and feed frames to the ingest service.

The server joins the room as a hidden participant ("blinder-ingest") and subscribes to every
phone's `camera` track. A phone joins as `phone-<device_id>`; before reading its video we look
that device up: it must be signed in to an account that may use Blinder, and every frame is
stored under that account. Unknown phones are ignored, and a phone that signs out (or whose
account is disabled or deleted) stops being read within RECHECK_SECONDS.
For each phone we look at up to INGEST_SAMPLE_FPS frames per second and keep its latest
`stats` data packet (Metal filter numbers, fps, faces blurred).
If the connection drops, it reconnects with backoff.
"""

from __future__ import annotations

import asyncio
import json
import time
import uuid
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from typing import Any

import numpy as np
from sqlalchemy import select

from blinder.accounts.service import can_use
from blinder.bus import DETECTIONS
from blinder.config import Settings
from blinder.db.models import Device, User
from blinder.db.session import Database
from blinder.ingest.service import IngestService
from blinder.logs import get_logger

log = get_logger(__name__)

INGEST_IDENTITY = "blinder-ingest"
PHONE_PREFIX = "phone-"
RECHECK_SECONDS = 15.0  # how quickly a signed-out phone stops being recorded
FORGET_AFTER = timedelta(minutes=5)  # drop a disconnected phone from the status page
MAX_PACKET = 16_384  # bytes; stats and detection packets are far smaller


@dataclass
class PhoneLink:
    """One phone in the room, as the status page shows it."""

    identity: str
    device_id: uuid.UUID | None = None
    user_id: uuid.UUID | None = None
    session_id: str | None = None
    connected: bool = False
    last_frame_at: datetime | None = None
    stats: dict[str, Any] | None = None
    detections_sent_at: float = 0.0  # monotonic time the last detections went to Kafka


def ingest_token(settings: Settings) -> str:
    from livekit import api

    return (
        api.AccessToken(settings.livekit_api_key, settings.livekit_api_secret.get_secret_value())
        .with_identity(INGEST_IDENTITY)
        .with_name("Blinder ingest")
        .with_grants(
            api.VideoGrants(
                room_join=True,
                room=settings.livekit_room,
                can_subscribe=True,
                can_publish=False,
                can_publish_data=False,
                hidden=True,
            )
        )
        .with_ttl(timedelta(hours=24))
        .to_jwt()
    )


def _rotate(image: np.ndarray, rotation: Any) -> np.ndarray:
    """Apply the rotation the phone attached to the frame, so text is upright for OCR."""
    name = str(getattr(rotation, "name", rotation))
    if name.endswith("90"):
        return np.ascontiguousarray(np.rot90(image, k=-1))
    if name.endswith("180"):
        return np.ascontiguousarray(np.rot90(image, k=2))
    if name.endswith("270"):
        return np.ascontiguousarray(np.rot90(image, k=1))
    return image


class LiveKitSource:
    def __init__(self, settings: Settings, ingest: IngestService, db: Database) -> None:
        self.settings = settings
        self.ingest = ingest
        self.db = db
        self.phones: dict[str, PhoneLink] = {}  # identity -> phone
        self._background: set[asyncio.Task[None]] = set()
        self._min_interval = 1.0 / max(0.5, settings.ingest_sample_fps)

    async def run(self) -> None:
        backoff = 1.0
        while True:
            try:
                await self._run_once()
                backoff = 1.0
            except asyncio.CancelledError:
                raise
            except Exception:
                log.exception("livekit.connection_failed", retry_in=backoff)
            for phone in self.phones.values():
                phone.connected = False
            await asyncio.sleep(backoff)
            backoff = min(backoff * 2, 30.0)

    async def _run_once(self) -> None:
        from livekit import rtc

        room = rtc.Room()
        disconnected = asyncio.Event()
        tasks: set[asyncio.Task[None]] = set()

        @room.on("track_subscribed")
        def _on_track(track: Any, publication: Any, participant: Any) -> None:
            if track.kind == rtc.TrackKind.KIND_VIDEO:
                # With simulcast, ask for the top (1080p) layer: the sharpest frames for OCR. Since
                # 5c54ebb the phone sends ONE 1080p layer, and the SDK raises on a non-simulcast
                # publication; that exception used to stop every frame from being read (0 frames
                # stored, so Claude never saw anything). Never let it block the consumer.
                if getattr(publication, "simulcasted", False):
                    try:
                        publication.set_video_quality(rtc.VideoQuality.VIDEO_QUALITY_HIGH)
                    except ValueError:
                        log.warning("livekit.quality_request_failed", sid=getattr(publication, "sid", None))
                task = asyncio.create_task(self._consume(rtc, track, participant.identity))
                tasks.add(task)
                task.add_done_callback(tasks.discard)

        @room.on("data_received")
        def _on_data(packet: Any) -> None:
            participant = getattr(packet, "participant", None)
            topic = getattr(packet, "topic", None)
            if topic not in ("stats", "detections") or participant is None or len(packet.data) > MAX_PACKET:
                return
            try:
                data = json.loads(bytes(packet.data).decode())
            except (ValueError, UnicodeDecodeError):
                log.warning("livekit.bad_data_packet", topic=topic)
                return
            phone = self.phones.setdefault(participant.identity, PhoneLink(participant.identity))
            if topic == "stats":
                phone.stats = data
            elif isinstance(data, dict) and phone.user_id is not None:
                self._forward_detections(phone, data)

        @room.on("participant_disconnected")
        def _on_left(participant: Any) -> None:
            if (phone := self.phones.get(participant.identity)) is not None:
                phone.connected = False
                log.info("livekit.phone_left", identity=participant.identity)

        @room.on("disconnected")
        def _on_disconnected(*_: Any) -> None:
            disconnected.set()

        await room.connect(
            self.settings.livekit_url,
            ingest_token(self.settings),
            options=rtc.RoomOptions(auto_subscribe=True),
        )
        log.info("livekit.connected", room=self.settings.livekit_room)
        try:
            await disconnected.wait()
        finally:
            for task in tasks:
                task.cancel()
            await room.disconnect()

    def _forward_detections(self, phone: PhoneLink, packet: dict[str, Any]) -> None:
        """The phone sends up to 5 detection packets a second (the dashboard draws them straight
        from LiveKit); Claude's scene check only needs the latest, so 1 per second goes to Kafka."""
        now = time.monotonic()
        if now - phone.detections_sent_at < 1.0:
            return
        phone.detections_sent_at = now
        message = {
            "user_id": str(phone.user_id),
            "device_id": str(phone.device_id),
            "t": packet.get("t"),
            "lang": packet.get("lang"),
            "items": packet.get("items", [])[:40],
        }
        task = asyncio.get_running_loop().create_task(
            self.ingest.bus.publish(DETECTIONS, message, key=str(phone.user_id))
        )
        self._background.add(task)
        task.add_done_callback(self._background.discard)

    async def account_for(self, identity: str) -> tuple[uuid.UUID, uuid.UUID] | None:
        """(device id, account id) when `identity` is a phone signed in to an account that may
        use Blinder right now; None otherwise (unknown, signed out, disabled or deleted)."""
        if not identity.startswith(PHONE_PREFIX):
            return None
        try:
            device_id = uuid.UUID(identity.removeprefix(PHONE_PREFIX))
        except ValueError:
            return None
        async with self.db.session() as s:
            user = (
                await s.execute(
                    select(User)
                    .join(Device, Device.user_id == User.id)
                    .where(Device.id == device_id, Device.revoked_at.is_(None))
                )
            ).scalar_one_or_none()
        return (device_id, user.id) if user is not None and can_use(user) else None

    async def _consume(self, rtc: Any, track: Any, identity: str) -> None:
        account = await self.account_for(identity)
        if account is None:
            log.warning("livekit.unknown_phone", identity=identity)  # not signed in: never recorded
            return
        device_id, user_id = account
        phone = self.phones.setdefault(identity, PhoneLink(identity))
        phone.device_id, phone.user_id, phone.connected = device_id, user_id, True
        phone.session_id = f"lk-{device_id}-{datetime.now(UTC):%Y%m%dT%H%M%S}"
        log.info("livekit.phone_video", identity=identity, user_id=str(user_id), session=phone.session_id)
        stream = rtc.VideoStream(track, format=rtc.VideoBufferType.RGB24)
        last = 0.0
        next_check = time.monotonic() + RECHECK_SECONDS
        try:
            async for event in stream:
                now = time.monotonic()
                if now - last < self._min_interval:
                    continue  # sample: the picker does not need all 15-30 fps
                last = now
                if now >= next_check:
                    next_check = now + RECHECK_SECONDS
                    if await self.account_for(identity) is None:
                        log.info("livekit.phone_signed_out", identity=identity)
                        break
                frame = event.frame
                rgb = np.frombuffer(frame.data, dtype=np.uint8).reshape(frame.height, frame.width, 3)
                bgr = np.ascontiguousarray(_rotate(rgb, getattr(event, "rotation", None))[:, :, ::-1])
                phone.last_frame_at = datetime.now(UTC)
                await self.ingest.offer(
                    bgr,
                    phone.last_frame_at,
                    phone.session_id,
                    phone.stats,
                    source="livekit",
                    user_id=user_id,
                    device_id=device_id,
                )
        finally:
            await stream.aclose()
            phone.connected = False

    def status(self) -> dict[str, Any]:
        """Heartbeat payload: every phone recorded recently, plus the ingest rates."""
        now = datetime.now(UTC)
        for identity, phone in list(self.phones.items()):
            stale = phone.last_frame_at is None or now - phone.last_frame_at > FORGET_AFTER
            if not phone.connected and stale:
                del self.phones[identity]
        return {
            "phones": [
                {
                    "identity": p.identity,
                    "device_id": str(p.device_id),
                    "user_id": str(p.user_id),
                    "connected": p.connected,
                    "last_frame_at": p.last_frame_at.isoformat() if p.last_frame_at else None,
                    "stats": p.stats,
                }
                for p in self.phones.values()
                if p.user_id is not None
            ],
            **self.ingest.rates(),
        }
