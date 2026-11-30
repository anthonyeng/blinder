"""Second video output: the phones' live video as Low-Latency HLS (docs/STREAMING.md).

The live helper view is WebRTC through LiveKit (a fraction of a second behind). HLS is what
Twitch and YouTube use for many viewers and for rewinding: it is 2-4 s behind, so here it is the
"replay the last minute" player and the fallback when WebRTC can't connect.

This process joins the LiveKit room as a hidden subscriber ("blinder-hls"), and for every phone
that is signed in to an account that may use Blinder (the same check as the ingest), pipes its
decoded video (≤ 15 fps) into ffmpeg, which re-encodes it on the Mac's hardware H.264 encoder and
publishes it to the local MediaMTX as rtsp://127.0.0.1:8554/live/<user_id>. MediaMTX packages it
as LL-HLS with a 60-second window. MediaMTX listens on 127.0.0.1 only; browsers reach it through
the API (GET /api/live/hls/<user_id>/..., admin session), so per-account privacy is unchanged:
the frames are the phone's, already face-blurred, and only the dashboard can watch them.

Run: `uv run python -m blinder.ingest.hls_bridge` (scripts/dev.sh starts it as "hls" when
MediaMTX is installed). It is separate from the ingest on purpose: if it fails, the ≤ 1 fps
frame ingest for search and OCR is not affected.
"""

from __future__ import annotations

import asyncio
import contextlib
import shutil
import time
import uuid
from datetime import timedelta
from typing import Any

import numpy as np
from sqlalchemy import select

from blinder.accounts.service import can_use
from blinder.config import Settings, get_settings
from blinder.db.models import Device, User
from blinder.db.session import Database
from blinder.logs import get_logger, setup_logging

log = get_logger(__name__)

HLS_IDENTITY = "blinder-hls"
PHONE_PREFIX = "phone-"
RTSP_BASE = "rtsp://127.0.0.1:8554/live"
WIDTH, HEIGHT = 720, 1280  # the phone's portrait frame; other sizes are scaled to it
MAX_FPS = 15.0
RECHECK_SECONDS = 15.0  # a phone that signs out stops being packaged within this
MAX_QUEUED_FRAMES = 3  # ffmpeg behind by more than this: drop frames, never block


def hls_token(settings: Settings) -> str:
    from livekit import api

    return (
        api.AccessToken(settings.livekit_api_key, settings.livekit_api_secret.get_secret_value())
        .with_identity(HLS_IDENTITY)
        .with_name("Blinder HLS")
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


async def account_for(db: Database, identity: str) -> uuid.UUID | None:
    """The account of a phone signed in to an account that may use Blinder, else None."""
    if not identity.startswith(PHONE_PREFIX):
        return None
    try:
        device_id = uuid.UUID(identity.removeprefix(PHONE_PREFIX))
    except ValueError:
        return None
    async with db.session() as s:
        user = (
            await s.execute(
                select(User)
                .join(Device, Device.user_id == User.id)
                .where(Device.id == device_id, Device.revoked_at.is_(None))
            )
        ).scalar_one_or_none()
    return user.id if user is not None and can_use(user) else None


def ffmpeg_command(user_id: uuid.UUID) -> list[str]:
    """Raw I420 frames on stdin -> hardware H.264 at 15 fps, a keyframe every second (= one HLS segment)."""
    return [
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin",
        "-use_wallclock_as_timestamps", "1",
        "-f", "rawvideo", "-pix_fmt", "yuv420p", "-s", f"{WIDTH}x{HEIGHT}", "-i", "pipe:0",
        # Constant 15 fps (frames duplicated or dropped against the wall clock) and a keyframe
        # every 15 frames: regular 1 s segments and 200 ms parts, which LL-HLS players need.
        "-fps_mode", "cfr", "-r", "15",
        "-c:v", "h264_videotoolbox", "-realtime", "1", "-profile:v", "high", "-bf", "0",
        "-b:v", "1800k", "-maxrate", "2500k", "-bufsize", "1800k",
        "-g", "15", "-force_key_frames", "expr:gte(t,n_forced*1)",
        "-f", "rtsp", "-rtsp_transport", "tcp", f"{RTSP_BASE}/{user_id}",
    ]  # fmt: skip


def to_i420(data: bytes | memoryview, width: int, height: int) -> bytes:
    """A frame's I420 planes at WIDTH x HEIGHT (nearest-neighbour when the phone or the SFU sent
    another size, e.g. the 360p simulcast layer: ffmpeg's raw input has one fixed size)."""
    if (width, height) == (WIDTH, HEIGHT):
        return bytes(data)
    buf = np.frombuffer(data, dtype=np.uint8)
    cw, ch = (width + 1) // 2, (height + 1) // 2
    y = buf[: width * height].reshape(height, width)
    u = buf[width * height : width * height + cw * ch].reshape(ch, cw)
    v = buf[width * height + cw * ch : width * height + 2 * cw * ch].reshape(ch, cw)

    def scale(plane: np.ndarray, w: int, h: int) -> np.ndarray:
        rows = (np.arange(h) * plane.shape[0] // h).clip(0, plane.shape[0] - 1)
        cols = (np.arange(w) * plane.shape[1] // w).clip(0, plane.shape[1] - 1)
        return plane[rows[:, None], cols[None, :]]

    return b"".join(
        np.ascontiguousarray(p).tobytes()
        for p in (
            scale(y, WIDTH, HEIGHT),
            scale(u, WIDTH // 2, HEIGHT // 2),
            scale(v, WIDTH // 2, HEIGHT // 2),
        )
    )


class HlsBridge:
    def __init__(self, settings: Settings, db: Database) -> None:
        self.settings = settings
        self.db = db

    async def run(self) -> None:
        backoff = 1.0
        while True:
            try:
                await self._run_once()
                backoff = 1.0
            except asyncio.CancelledError:
                raise
            except Exception:
                log.exception("hls.connection_failed", retry_in=backoff)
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
                # Ask for the top simulcast layer, like the dashboard: then the phone encodes only
                # that one (dynacast).
                publication.set_video_quality(rtc.VideoQuality.VIDEO_QUALITY_HIGH)
                task = asyncio.create_task(self._package(rtc, track, participant.identity))
                tasks.add(task)
                task.add_done_callback(tasks.discard)

        @room.on("disconnected")
        def _on_disconnected(*_: Any) -> None:
            disconnected.set()

        await room.connect(
            self.settings.livekit_url, hls_token(self.settings), options=rtc.RoomOptions(auto_subscribe=True)
        )
        log.info("hls.connected", room=self.settings.livekit_room)
        try:
            await disconnected.wait()
        finally:
            for task in tasks:
                task.cancel()
            await room.disconnect()

    async def _package(self, rtc: Any, track: Any, identity: str) -> None:
        user_id = await account_for(self.db, identity)
        if user_id is None:
            log.warning("hls.unknown_phone", identity=identity)  # not signed in: never packaged
            return
        proc = await asyncio.create_subprocess_exec(*ffmpeg_command(user_id), stdin=asyncio.subprocess.PIPE)
        assert proc.stdin is not None
        log.info("hls.phone_video", identity=identity, user_id=str(user_id), pid=proc.pid)
        stream = rtc.VideoStream(track, format=rtc.VideoBufferType.I420)
        frame_bytes = WIDTH * HEIGHT * 3 // 2
        last = 0.0
        sent = dropped = 0
        next_check = time.monotonic() + RECHECK_SECONDS
        try:
            async for event in stream:
                now = time.monotonic()
                if now - last < 1 / MAX_FPS - 0.004:
                    continue
                if proc.returncode is not None:
                    log.warning("hls.ffmpeg_exited", code=proc.returncode)
                    break
                if now >= next_check:
                    next_check = now + RECHECK_SECONDS
                    if await account_for(self.db, identity) is None:
                        log.info("hls.phone_signed_out", identity=identity)
                        break
                last = now
                if proc.stdin.transport.get_write_buffer_size() > MAX_QUEUED_FRAMES * frame_bytes:
                    dropped += 1
                    continue
                frame = event.frame
                proc.stdin.write(to_i420(frame.data, frame.width, frame.height))
                sent += 1
                if sent % 900 == 0:  # about once a minute
                    log.info("hls.frames", identity=identity, sent=sent, dropped=dropped)
        finally:
            await stream.aclose()
            with contextlib.suppress(Exception):
                proc.stdin.close()
            try:
                await asyncio.wait_for(proc.wait(), timeout=3)
            except TimeoutError:
                proc.kill()
            log.info("hls.phone_stopped", identity=identity, sent=sent, dropped=dropped)


async def main() -> None:
    if shutil.which("ffmpeg") is None:
        raise SystemExit("ffmpeg is not installed (brew install ffmpeg)")
    settings = get_settings()
    setup_logging("hls", settings.log_level)
    db = Database(settings.database_url, pool_size=2)
    try:
        await HlsBridge(settings, db).run()
    finally:
        await db.close()


if __name__ == "__main__":
    asyncio.run(main())
