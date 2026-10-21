"""Pull the phone's live video from LiveKit (WebRTC) and feed frames to the ingest service.

The server joins the room as a hidden participant ("blinder-ingest"), subscribes to the
phone's `camera` track, looks at up to INGEST_SAMPLE_FPS frames per second, and also
listens to the phone's `stats` data packets (Metal filter numbers, fps, faces blurred).
If the connection drops, it reconnects with backoff.
"""

from __future__ import annotations

import asyncio
import json
import time
from datetime import UTC, datetime, timedelta
from typing import Any

import numpy as np

from blinder.config import Settings
from blinder.db.session import Database
from blinder.ingest.service import IngestService
from blinder.logs import get_logger

log = get_logger(__name__)

INGEST_IDENTITY = "blinder-ingest"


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
        self.phone_identity: str | None = None
        self.phone_connected = False
        self.last_stats: dict[str, Any] | None = None
        self.session_id: str | None = None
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
            self.phone_connected = False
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
                task = asyncio.create_task(self._consume(rtc, track, participant.identity))
                tasks.add(task)
                task.add_done_callback(tasks.discard)

        @room.on("data_received")
        def _on_data(packet: Any) -> None:
            if getattr(packet, "topic", None) != "stats":
                return
            try:
                self.last_stats = json.loads(bytes(packet.data).decode())
            except (ValueError, UnicodeDecodeError):
                log.warning("livekit.bad_stats_packet")

        @room.on("participant_disconnected")
        def _on_left(participant: Any) -> None:
            if participant.identity == self.phone_identity:
                self.phone_connected = False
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

    async def _consume(self, rtc: Any, track: Any, identity: str) -> None:
        self.phone_identity = identity
        self.phone_connected = True
        self.session_id = f"lk-{identity}-{datetime.now(UTC):%Y%m%dT%H%M%S}"
        log.info("livekit.phone_video", identity=identity, session=self.session_id)
        stream = rtc.VideoStream(track, format=rtc.VideoBufferType.RGB24)
        last = 0.0
        try:
            async for event in stream:
                now = time.monotonic()
                if now - last < self._min_interval:
                    continue  # sample: the picker does not need all 15-30 fps
                last = now
                frame = event.frame
                rgb = np.frombuffer(frame.data, dtype=np.uint8).reshape(frame.height, frame.width, 3)
                bgr = np.ascontiguousarray(_rotate(rgb, getattr(event, "rotation", None))[:, :, ::-1])
                await self.ingest.offer(
                    bgr, datetime.now(UTC), self.session_id, self.last_stats, source="livekit"
                )
        finally:
            await stream.aclose()
            self.phone_connected = False

    def status(self) -> dict[str, Any]:
        return {
            "phone_connected": self.phone_connected,
            "identity": self.phone_identity,
            "session_id": self.session_id,
            "last_frame_at": self.ingest.last_frame_at.isoformat() if self.ingest.last_frame_at else None,
            "stats": self.last_stats,
            **self.ingest.rates(),
        }
