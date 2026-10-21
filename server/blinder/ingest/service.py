"""From a raw frame to a stored, searchable frame.

    raw frame ─► FramePicker (keep ≤ 1/s, sharp, bright enough, new)
              ─► brighten if dark (CLAHE + gamma)
              ─► blur faces again (server-side guard; the phone already did)
              ─► JPEG ─► MinIO      row ─► PostgreSQL      message ─► Kafka "frames.kept"

Used by the LiveKit subscriber (full mode) and by POST /api/frames (lite mode / fallback).
"""

from __future__ import annotations

import asyncio
import time
import uuid
from collections import deque
from datetime import UTC, datetime
from typing import Any

import cv2

from blinder import metrics
from blinder.bus import FRAMES_KEPT, Bus
from blinder.config import Settings
from blinder.db.models import Frame
from blinder.db.session import Database
from blinder.logs import get_logger
from blinder.storage.images import ImageStore
from blinder.telemetry import span
from blinder.vision.enhance import enhance_dark, needs_enhancement
from blinder.vision.faces import FaceBlurrer
from blinder.vision.picker import Candidate, FramePicker, PickerConfig
from blinder.vision.quality import Image

log = get_logger(__name__)

JPEG_QUALITY = 85


class IngestService:
    def __init__(
        self, settings: Settings, db: Database, images: ImageStore, bus: Bus, faces: FaceBlurrer | None
    ) -> None:
        self.settings = settings
        self.db = db
        self.images = images
        self.bus = bus
        self.faces = faces
        self.picker_config = PickerConfig(
            max_kept_fps=settings.max_kept_fps, heartbeat_seconds=settings.heartbeat_keep_seconds
        )
        self._pickers: dict[str, FramePicker] = {}
        self._lock = asyncio.Lock()
        # rolling counters for the live status page
        self.received: deque[float] = deque(maxlen=600)
        self.kept: deque[float] = deque(maxlen=600)
        self.last_frame_at: datetime | None = None

    def _picker(self, session_id: str) -> FramePicker:
        if session_id not in self._pickers:
            self._pickers[session_id] = FramePicker(self.picker_config)
        return self._pickers[session_id]

    async def offer(
        self,
        image: Image,
        captured_at: datetime,
        session_id: str,
        phone_scores: dict[str, Any] | None = None,
        source: str = "livekit",
    ) -> tuple[str, uuid.UUID | None]:
        """Look at one frame. Returns (verdict for this frame, id of a frame stored now or None)."""
        metrics.FRAMES_RECEIVED.labels(source=source).inc()
        self.received.append(time.monotonic())
        self.last_frame_at = captured_at
        async with self._lock:  # one picker decision at a time per process keeps the slots honest
            kept, verdict = await asyncio.to_thread(
                self._picker(session_id).offer, image, captured_at, phone_scores
            )
        if verdict in ("dark", "blurry", "repeat"):
            metrics.FRAMES_REJECTED.labels(reason=verdict).inc()
        stored = await self._store(kept, session_id, source) if kept else None
        return verdict, stored

    async def tick(self, source: str = "livekit") -> None:
        """Close picker slots whose time is up (called a few times per second)."""
        now = datetime.now(UTC)
        for session_id, picker in list(self._pickers.items()):
            async with self._lock:
                kept = picker.flush(now)
            if kept:
                await self._store(kept, session_id, source)

    async def _store(self, cand: Candidate, session_id: str, source: str) -> uuid.UUID:
        with span("ingest.store", source=source):
            return await self._store_traced(cand, session_id, source)

    async def _store_traced(self, cand: Candidate, session_id: str, source: str) -> uuid.UUID:
        frame_id = uuid.uuid4()
        t0 = time.perf_counter()
        jpeg, enhanced, faces = await asyncio.to_thread(self._prepare, cand.image, cand.quality.brightness)
        metrics.INGEST_STEP_SECONDS.labels(step="prepare").observe(time.perf_counter() - t0)

        key = f"{session_id}/{cand.captured_at:%Y%m%d}/{frame_id}.jpg"
        t1 = time.perf_counter()
        await self.images.put(key, jpeg)
        metrics.INGEST_STEP_SECONDS.labels(step="store_image").observe(time.perf_counter() - t1)
        height, width = cand.image.shape[:2]
        try:
            async with self.db.session() as s:
                s.add(
                    Frame(
                        id=frame_id,
                        session_id=session_id,
                        captured_at=cand.captured_at,
                        image_key=key,
                        width=width,
                        height=height,
                        sharpness=round(cand.quality.sharpness, 2),
                        brightness=round(cand.quality.brightness, 4),
                        novelty=round(min(cand.novelty, 1.0), 4),
                        informativeness=round(cand.quality.informativeness, 4),
                        enhanced=enhanced,
                        faces_blurred=faces,
                        phone_scores=cand.phone_scores,
                    )
                )
        except Exception:
            await self.images.delete_many([key])  # never leave an image without its row
            raise
        await self.bus.publish(
            FRAMES_KEPT,
            {
                "frame_id": str(frame_id),
                "session_id": session_id,
                "captured_at": cand.captured_at.isoformat(),
                "image_key": key,
                "width": width,
                "height": height,
            },
            key=str(frame_id),
        )
        metrics.FRAMES_KEPT.labels(source=source).inc()
        self.kept.append(time.monotonic())
        metrics.INGEST_STEP_SECONDS.labels(step="total").observe(time.perf_counter() - t0)
        log.info(
            "ingest.kept",
            frame_id=str(frame_id),
            sharpness=round(cand.quality.sharpness),
            enhanced=enhanced,
            faces=faces,
        )
        return frame_id

    def _prepare(self, image: Image, brightness: float) -> tuple[bytes, bool, int]:
        enhanced = needs_enhancement(brightness)
        if enhanced:
            image = enhance_dark(image)
        faces = 0
        if self.faces is not None:
            image, faces = self.faces.blur(image)
            if faces:
                metrics.FACES_BLURRED.inc(faces)
        ok, buffer = cv2.imencode(".jpg", image, [cv2.IMWRITE_JPEG_QUALITY, JPEG_QUALITY])
        if not ok:
            raise RuntimeError("JPEG encoding failed")
        return buffer.tobytes(), enhanced, faces

    def rates(self) -> dict[str, float | int]:
        now = time.monotonic()
        received_5s = sum(1 for t in self.received if now - t <= 5)
        kept_5s = sum(1 for t in self.kept if now - t <= 5)
        kept_60s = sum(1 for t in self.kept if now - t <= 60)
        return {
            "received_fps": round(received_5s / 5, 2),
            "kept_fps": round(kept_5s / 5, 2),
            "kept_last_minute": kept_60s,
        }
