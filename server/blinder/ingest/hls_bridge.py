"""Second video output: the phones' live video as Low-Latency HLS (docs/STREAMING.md).

The live helper view is WebRTC through LiveKit (a fraction of a second behind). HLS is what
Twitch and YouTube use for many viewers and for rewinding: it is 2-4 s behind, so here it is the
"replay the last minute" player and the fallback when WebRTC can't connect.

This process joins every person room with a phone publishing in it (`person-<account id>`,
blinder/ingest/rooms.py) as a hidden subscriber ("blinder-hls"), and for every phone signed in to
that room's account, which may use Blinder (the same check as the ingest), pipes its
decoded video (≤ 15 fps) into ffmpeg, which re-encodes it on the Mac's hardware H.264 encoder and
publishes it to the local MediaMTX as rtsp://127.0.0.1:8554/live/<user_id>. MediaMTX packages it
as LL-HLS with a 60-second window. MediaMTX listens on 127.0.0.1 only; browsers reach it through
the API (GET /api/live/hls/<user_id>/... with the admin session, or
GET /api/family/people/<user_id>/hls/... for a family member linked to that person), so
per-account privacy is unchanged: the frames are the phone's, already face-blurred.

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
from typing import Any

import numpy as np

from blinder.config import Settings, get_settings
from blinder.db.session import Database
from blinder.ingest.rooms import (
    PhonePresence,
    RoomFollower,
    phone_account,
    reader_token,
    stay_while_phones,
)
from blinder.logs import get_logger, setup_logging

log = get_logger(__name__)

HLS_IDENTITY = "blinder-hls"
RTSP_BASE = "rtsp://127.0.0.1:8554/live"
WIDTH, HEIGHT = 720, 1280  # the phone's portrait frame; other sizes are scaled to it
MAX_FPS = 15.0
RECHECK_SECONDS = 15.0  # a phone that signs out stops being packaged within this
MAX_QUEUED_FRAMES = 3  # ffmpeg behind by more than this: drop frames, never block


def hls_token(settings: Settings, room: str) -> str:
    return reader_token(settings, HLS_IDENTITY, "Blinder HLS", room)


async def account_for(db: Database, identity: str, room: str) -> uuid.UUID | None:
    """The account of a phone of `room`'s account that may use Blinder now, else None."""
    account = await phone_account(db, identity, room)
    return account[1] if account else None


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
        """Join every person room with a phone publishing in it (one session per room)."""
        await RoomFollower(self.settings, self._room_session, "hls").run()

    async def _room_session(self, room_name: str) -> None:
        from livekit import rtc

        room = rtc.Room()
        disconnected = asyncio.Event()
        presence = PhonePresence()
        presence.watch(room)
        tasks: set[asyncio.Task[None]] = set()

        @room.on("track_subscribed")
        def _on_track(track: Any, publication: Any, participant: Any) -> None:
            if track.kind == rtc.TrackKind.KIND_VIDEO:
                # Ask for the top simulcast layer, like the dashboard: then the phone encodes only
                # that one (dynacast). The phone sends one layer since 5c54ebb, and the SDK raises
                # on a non-simulcast publication: never let that stop the packaging.
                if getattr(publication, "simulcasted", False):
                    with contextlib.suppress(ValueError):
                        publication.set_video_quality(rtc.VideoQuality.VIDEO_QUALITY_HIGH)
                task = asyncio.create_task(self._package(rtc, track, participant.identity, room_name))
                tasks.add(task)
                task.add_done_callback(tasks.discard)

        @room.on("disconnected")
        def _on_disconnected(*_: Any) -> None:
            disconnected.set()

        await room.connect(
            self.settings.livekit_url,
            hls_token(self.settings, room_name),
            options=rtc.RoomOptions(auto_subscribe=True),
        )
        log.info("hls.connected", room=room_name)
        try:
            await stay_while_phones(room, presence, disconnected)
        finally:
            for task in tasks:
                task.cancel()
            await room.disconnect()

    async def _package(self, rtc: Any, track: Any, identity: str, room: str) -> None:
        user_id = await account_for(self.db, identity, room)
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
                    if await account_for(self.db, identity, room) is None:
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
