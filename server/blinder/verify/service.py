"""`blinder verify`: Claude checks the phones' detection boxes against their live video.

The process joins every person room with a phone publishing in it (`person-<account id>`,
blinder/ingest/rooms.py) as a hidden participant ("blinder-verify"), subscribes to its signed-in
phones' cameras and listens to their `detections` packets. About every
VERIFY_INTERVAL_SECONDS per phone, right after a packet arrives (so the video frame matches it),
it draws the packet's boxes with numbers on the newest frame (at most 1024 px), asks Claude once
what each box really is and what clearly visible things no box covers, and:

- publishes the answer on the data topic "verified" into that person's room: their phone, the team
  dashboards and their family watching it (docs/API.md, "Claude's verified labels");
- appends one line per box / missed object to models/claude-teacher/data/live_corrections/
  <date>.jsonl (gitignored): future fine-tune data, e.g. the hard "wallet, not phone" cases.

Nothing runs for a phone that sends no packets (not streaming), with VERIFY_WATCHED_ONLY=1
nothing runs while nobody (team dashboard or family) watches that person's room, and spend is
capped per hour (verify/claude.py).
"""

from __future__ import annotations

import asyncio
import json
import shutil
import time
import uuid
from dataclasses import dataclass, field
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

from blinder.config import REPO_ROOT, SHARED_DIR, Settings
from blinder.db.session import Database
from blinder.ingest.livekit_source import MAX_PACKET, PHONE_PREFIX, RECHECK_SECONDS, _rotate
from blinder.ingest.rooms import (
    PhonePresence,
    RoomFollower,
    http_url,
    phone_account,
    reader_token,
    stay_while_phones,
)
from blinder.logs import get_logger
from blinder.verify.boxes import (
    clean_box,
    crop_box,
    draw_numbered,
    fit_size,
    jpeg_b64,
    jpeg_bytes,
    to_pixels,
)
from blinder.verify.claude import CallResult, ClaudeVerifier, Numbered

log = get_logger(__name__)

VERIFY_IDENTITY = "blinder-verify"
DASHBOARD_PREFIX = "dashboard-"
VIEWER_PREFIXES = (DASHBOARD_PREFIX, "family-")  # the team's Live page, a family member's /home
WATCHERS_CACHE_SECONDS = 5.0
TOPIC_IN = "detections"
TOPIC_OUT = "verified"
MAX_BOXES = 12  # the phone sends at most 12 boxes
VIDEO_LAG = 0.15  # s: a packet arrives this much before the video frame it was made from
FRESH_FRAME = 1.0  # s: an older frame means the video stalled; skip the cycle
LOG_DIR = REPO_ROOT / "models" / "claude-teacher" / "data" / "live_corrections"
MIN_FREE_BYTES = 2 * 1024**3  # stop writing training data below 2 GB free
COST_LOG_SECONDS = 60.0

_VOCABULARY = json.loads((SHARED_DIR / "vocabulary.json").read_text(encoding="utf-8"))
ENGLISH: dict[str, str] = {item["id"]: item["en"] for item in _VOCABULARY["items"]}


def english_name(item_id: str) -> str:
    """The phone's id as Claude reads it: the vocabulary's English name, else the open-vocabulary
    id spelled out ("door_handle" -> "door handle")."""
    return ENGLISH.get(item_id) or item_id.replace("_", " ")


def number_items(items: Any) -> list[Numbered]:
    """The packet's boxed items, numbered 1..n in the phone's order (best first)."""
    numbered: list[Numbered] = []
    for item in items if isinstance(items, list) else []:
        if len(numbered) >= MAX_BOXES or not isinstance(item, dict) or not isinstance(item.get("id"), str):
            continue
        box = clean_box(item.get("box"))
        if box is None:
            continue
        try:
            conf = float(item.get("conf", 0))
        except (TypeError, ValueError):
            conf = 0.0
        text = item.get("text")
        name = f'sign "{text}"' if isinstance(text, str) and text else english_name(item["id"])
        numbered.append(Numbered(len(numbered) + 1, item["id"], name, conf, str(item.get("src", "")), box))
    return numbered


def verified_packet(t: Any, identity: str, numbered: list[Numbered], result: CallResult) -> dict[str, Any]:
    """The "verified" data packet (docs/API.md): Claude's label for each phone box it judged
    (`was` = the phone's id) and the objects it found unboxed (`was` = null)."""
    by_n = {b.n: b for b in numbered}
    items: list[dict[str, Any]] = []
    verdict = result.verdict
    if verdict is not None:
        for v in verdict.boxes:
            b = by_n[v.n]
            items.append(
                {
                    "box": b.box,
                    "label": v.label,
                    "conf": v.confidence,
                    "was": b.id,
                    "src": b.src,
                    "correct": v.correct,
                }
            )
        for m in verdict.missed:
            items.append(
                {
                    "box": m.box,
                    "label": m.label,
                    "conf": m.confidence,
                    "was": None,
                    "src": None,
                    "correct": None,
                }
            )
    return {
        "t": t,
        "at": int(time.time() * 1000),
        "phone": identity,
        "model": result.model,
        "items": items,
    }


def log_records(
    packet: dict[str, Any], numbered: list[Numbered], result: CallResult, device_id: uuid.UUID | None
) -> list[dict[str, Any]]:
    """One JSONL record per judged box and per missed object."""
    at = datetime.now(UTC).isoformat(timespec="milliseconds").replace("+00:00", "Z")
    by_n = {b.n: b for b in numbered}
    common = {
        "at": at,
        "t": packet.get("t"),
        "device": str(device_id) if device_id else None,
        "model": result.model,
    }
    records: list[dict[str, Any]] = []
    if result.verdict is None:
        return records
    for v in result.verdict.boxes:
        b = by_n[v.n]
        records.append(
            {
                **common,
                "kind": "box",
                "box": b.box,
                "crop": crop_box(b.box),
                "src": b.src,
                "original": b.id,
                "original_conf": round(b.conf, 3),
                "claude": v.label,
                "claude_conf": v.confidence,
                "correct": v.correct,
            }
        )
    for m in result.verdict.missed:
        records.append(
            {
                **common,
                "kind": "missed",
                "box": m.box,
                "crop": crop_box(m.box),
                "src": None,
                "original": None,
                "original_conf": None,
                "claude": m.label,
                "claude_conf": m.confidence,
                "correct": None,
            }
        )
    return records


def verify_token(settings: Settings, room: str) -> str:
    return reader_token(settings, VERIFY_IDENTITY, "Blinder verifier", room, publish_data=True)


@dataclass
class Phone:
    identity: str
    room: str = ""  # the person room it publishes in
    device_id: uuid.UUID | None = None
    user_id: uuid.UUID | None = None
    checked_at: float = -1e9  # monotonic time of the last account check
    frame: Any = None  # newest livekit VideoFrame (converted only when a cycle needs it)
    rotation: Any = None
    frame_at: float = -1e9
    last_cycle: float = -1e9
    busy: bool = False
    cycles: int = 0
    corrections: int = 0
    missed: int = 0


@dataclass
class Stats:
    examples: list[str] = field(default_factory=list)  # newest corrections, "phone -> wallet"
    avg_ms: float = 0.0


class VerifyService:
    def __init__(
        self,
        settings: Settings,
        db: Database | None,
        verifier: ClaudeVerifier,
        log_dir: Path = LOG_DIR,
    ) -> None:
        self.settings = settings
        self.db = db
        self.verifier = verifier
        self.log_dir = log_dir
        self.phones: dict[str, Phone] = {}
        self.stats = Stats()
        self.rooms: dict[str, Any] = {}  # person room -> our connected rtc.Room
        self._watchers: dict[str, tuple[float, int]] = {}  # room -> (checked at, viewers)
        self._tasks: set[asyncio.Task[Any]] = set()
        self._last_cost_log = time.monotonic()
        self._low_disk_logged = False

    # ------------------------------------------------------------------ LiveKit
    async def run(self) -> None:
        if not self.verifier.available:
            log.warning("verify.no_key", hint="ANTHROPIC_API_KEY is not set: the verifier stays idle")
        log.info(
            "verify.started",
            model=self.verifier.model,
            max_usd_per_hour=self.settings.verify_max_usd_per_hour,
        )
        await RoomFollower(self.settings, self._room_session, "verify").run()

    async def _room_session(self, room_name: str) -> None:
        from livekit import rtc

        room = rtc.Room()
        disconnected = asyncio.Event()
        presence = PhonePresence()
        presence.watch(room)
        tasks: set[asyncio.Task[Any]] = set()

        @room.on("track_subscribed")
        def _on_track(track: Any, publication: Any, participant: Any) -> None:
            if track.kind == rtc.TrackKind.KIND_VIDEO and participant.identity.startswith(PHONE_PREFIX):
                tasks.add(self._spawn(self._consume(rtc, track, participant.identity, room_name)))

        @room.on("data_received")
        def _on_data(packet: Any) -> None:
            participant = getattr(packet, "participant", None)
            if (
                getattr(packet, "topic", None) != TOPIC_IN
                or participant is None
                or len(packet.data) > MAX_PACKET
            ):
                return
            phone = self.phones.get(participant.identity)
            if phone is None or phone.user_id is None:
                return  # its video is not (or no longer) read: unknown or signed-out phone
            now = time.monotonic()
            if phone.busy or now - phone.last_cycle < self.settings.verify_interval_seconds:
                return
            try:
                data = json.loads(bytes(packet.data).decode())
            except (ValueError, UnicodeDecodeError):
                return
            if isinstance(data, dict):
                phone.busy, phone.last_cycle = True, now
                tasks.add(self._spawn(self._cycle(rtc, phone, data)))

        @room.on("participant_disconnected")
        def _on_left(participant: Any) -> None:
            self.phones.pop(participant.identity, None)

        @room.on("disconnected")
        def _on_disconnected(*_: Any) -> None:
            disconnected.set()

        await room.connect(
            self.settings.livekit_url,
            verify_token(self.settings, room_name),
            options=rtc.RoomOptions(auto_subscribe=True),
        )
        self.rooms[room_name] = room
        log.info("verify.connected", room=room_name)
        try:
            await stay_while_phones(room, presence, disconnected)
        finally:
            self.rooms.pop(room_name, None)
            self._watchers.pop(room_name, None)
            for task in list(tasks):
                task.cancel()
            for identity in presence.seen:
                if (phone := self.phones.get(identity)) is not None and phone.room == room_name:
                    del self.phones[identity]
            await room.disconnect()

    def _spawn(self, coro: Any) -> asyncio.Task[Any]:
        task = asyncio.get_running_loop().create_task(coro)
        self._tasks.add(task)
        task.add_done_callback(self._tasks.discard)
        return task

    def dashboards(self) -> list[str]:
        """Team dashboards in any person room (family viewers are hidden: see _watched)."""
        return [
            p.identity
            for room in self.rooms.values()
            for p in room.remote_participants.values()
            if p.identity.startswith(DASHBOARD_PREFIX)
        ]

    async def _watched(self, room_name: str) -> bool:
        """Someone watches this person's room: a team dashboard or a family member. Family viewers
        join hidden, so they are counted from the server's participant list (cached a few s)."""
        now = time.monotonic()
        checked_at, viewers = self._watchers.get(room_name, (-1e9, 0))
        if now - checked_at < WATCHERS_CACHE_SECONDS:
            return viewers > 0
        from livekit import api

        lk = api.LiveKitAPI(
            http_url(self.settings.livekit_url),
            self.settings.livekit_api_key,
            self.settings.livekit_api_secret.get_secret_value(),
        )
        try:
            listed = await lk.room.list_participants(api.ListParticipantsRequest(room=room_name))
            viewers = sum(1 for p in listed.participants if p.identity.startswith(VIEWER_PREFIXES))
        except Exception:
            viewers = 0  # cannot tell: spend nothing
        finally:
            await lk.aclose()
        self._watchers[room_name] = (now, viewers)
        return viewers > 0

    async def _allowed(self, phone: Phone) -> bool:
        """Signed in to the room's account, which may use Blinder and whose plan has not ended
        (checked every RECHECK_SECONDS)."""
        now = time.monotonic()
        if now - phone.checked_at < RECHECK_SECONDS:
            return phone.user_id is not None
        phone.checked_at = now
        account = await phone_account(self.db, phone.identity, phone.room)
        phone.device_id, phone.user_id = account if account else (None, None)
        return account is not None

    async def _consume(self, rtc: Any, track: Any, identity: str, room: str) -> None:
        phone = self.phones.setdefault(identity, Phone(identity, room))
        if phone.room != room:  # the same phone in a new session (or another room): check again
            self.phones[identity] = phone = Phone(identity, room)
        if not await self._allowed(phone):
            log.info("verify.phone_ignored", identity=identity)  # not signed in: never looked at
            return
        log.info("verify.phone_video", identity=identity)
        stream = rtc.VideoStream(track, capacity=2)
        try:
            async for event in stream:
                phone.frame, phone.rotation, phone.frame_at = event.frame, event.rotation, time.monotonic()
        finally:
            await stream.aclose()
            phone.frame = None

    # ------------------------------------------------------------------ one cycle
    async def _cycle(self, rtc: Any, phone: Phone, packet: dict[str, Any]) -> None:
        try:
            await asyncio.sleep(VIDEO_LAG)  # let the video catch up with the packet
            if not await self._allowed(phone):
                return
            if self.settings.verify_watched_only and not await self._watched(phone.room):
                return
            frame = phone.frame
            if frame is None or time.monotonic() - phone.frame_at > FRESH_FRAME:
                return
            numbered = number_items(packet.get("items"))
            prepared = await asyncio.to_thread(prepare_image, rtc, frame, phone.rotation, numbered)
            image_b64, width, height, full = prepared
            result = await self.verifier.check(image_b64, width, height, numbered)
            if result is None:
                return
            self._record_stats(phone, numbered, result)
            if result.verdict is not None:
                out = verified_packet(packet.get("t"), phone.identity, numbered, result)
                await self._publish(phone, out)
                records = log_records(packet, numbered, result, phone.device_id)
                await asyncio.to_thread(self._write_log, records, full)
            self._log_cost()
        except asyncio.CancelledError:
            raise
        except Exception:
            log.exception("verify.cycle_failed", identity=phone.identity)
        finally:
            phone.busy = False

    async def _publish(self, phone: Phone, packet: dict[str, Any]) -> None:
        """Into the phone's own person room only: its phone, the team dashboards and its family
        watching it. Nobody in another person's room ever receives it."""
        room = self.rooms.get(phone.room)
        if room is None:
            return
        await room.local_participant.publish_data(
            json.dumps(packet, separators=(",", ":")),
            reliable=True,
            topic=TOPIC_OUT,
        )

    def _record_stats(self, phone: Phone, numbered: list[Numbered], result: CallResult) -> None:
        phone.cycles += 1
        n = phone.cycles
        self.stats.avg_ms += (result.ms - self.stats.avg_ms) / min(n, 50)
        if result.verdict is None:
            return
        by_n = {b.n: b for b in numbered}
        for v in result.verdict.boxes:
            if not v.correct:
                phone.corrections += 1
                self.stats.examples = [f"{by_n[v.n].name} -> {v.label}", *self.stats.examples][:8]
        phone.missed += len(result.verdict.missed)
        for m in result.verdict.missed:
            self.stats.examples = [f"(missed) {m.label}", *self.stats.examples][:8]

    def _write_log(self, records: list[dict[str, Any]], full: Image.Image | None) -> None:
        if not records:
            return
        self.log_dir.mkdir(parents=True, exist_ok=True)
        if shutil.disk_usage(self.log_dir).free < MIN_FREE_BYTES:
            if not self._low_disk_logged:
                self._low_disk_logged = True
                log.warning("verify.low_disk", hint="under 2 GB free: corrections are no longer written")
            return
        if self.settings.verify_save_frames and full is not None:
            crops = self.log_dir / "crops"
            crops.mkdir(exist_ok=True)
            for record in records:
                if record["correct"] is True:
                    continue  # only the hard cases: wrong names and missed objects
                name = f"{uuid.uuid4().hex}.jpg"
                left, top, right, bottom = to_pixels(record["crop"], *full.size)
                (crops / name).write_bytes(jpeg_bytes(full.crop((left, top, right, bottom))))
                record["image"] = f"crops/{name}"
        path = self.log_dir / f"{datetime.now(UTC):%Y-%m-%d}.jsonl"
        with path.open("a", encoding="utf-8") as fh:
            for record in records:
                fh.write(json.dumps(record, ensure_ascii=False) + "\n")

    def _log_cost(self) -> None:
        now = time.monotonic()
        if now - self._last_cost_log < COST_LOG_SECONDS:
            return
        self._last_cost_log = now
        budget = self.verifier.budget
        log.info(
            "verify.cost",
            calls=budget.calls,
            total_usd=round(budget.total_usd, 4),
            last_hour_usd=round(budget.last_hour(), 4),
            usd_per_hour=round(budget.per_hour(), 4),
            avg_ms=round(self.stats.avg_ms),
            examples=self.stats.examples[:4],
        )

    def status(self) -> dict[str, Any]:
        budget = self.verifier.budget
        return {
            "model": self.verifier.model,
            "calls": budget.calls,
            "total_usd": round(budget.total_usd, 4),
            "last_hour_usd": round(budget.last_hour(), 4),
            "max_usd_per_hour": budget.max_usd_per_hour,
            "claude": "ok" if self.verifier.gate.open else self.verifier.gate.reason,
            "avg_ms": round(self.stats.avg_ms),
            "dashboards": len(self.dashboards()),
            "phones": [
                {"identity": p.identity, "cycles": p.cycles, "corrections": p.corrections, "missed": p.missed}
                for p in self.phones.values()
                if p.user_id is not None
            ],
            "examples": self.stats.examples,
        }


def prepare_image(
    rtc: Any, frame: Any, rotation: Any, numbered: list[Numbered]
) -> tuple[str, int, int, Image.Image]:
    """The newest video frame, upright, downscaled to <= 1024 px with the numbered boxes drawn
    (base64 JPEG for Claude), plus the full-size frame for training crops."""
    rgb_frame = frame.convert(rtc.VideoBufferType.RGB24)
    rgb = np.frombuffer(rgb_frame.data, dtype=np.uint8).reshape(rgb_frame.height, rgb_frame.width, 3)
    full = Image.fromarray(_rotate(rgb, rotation))
    width, height = fit_size(*full.size)
    small = full.resize((width, height), Image.Resampling.BILINEAR)
    drawn = draw_numbered(small, [(b.n, b.box) for b in numbered])
    return jpeg_b64(drawn), width, height, full


async def run_verify(settings: Settings) -> None:
    db = Database(settings.database_url, pool_size=2)
    service = VerifyService(settings, db, ClaudeVerifier(settings))

    async def heartbeat() -> None:
        while True:
            try:
                await db.heartbeat("verify", service.status())
            except Exception:
                log.warning("verify.heartbeat_failed")
            await asyncio.sleep(5)

    try:
        await asyncio.gather(service.run(), heartbeat())
    finally:
        await db.close()
