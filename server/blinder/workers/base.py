"""Shared worker loop: OCR, objects and embeddings each consume Kafka "frames.kept" in
their own consumer group (so all three see every frame, in parallel), store their
result, and the LAST one to finish a frame publishes "frames.ready".
"""

from __future__ import annotations

import asyncio
import time
import uuid
from abc import ABC, abstractmethod
from datetime import UTC, datetime
from typing import Any, ClassVar

import cv2
import numpy as np
from sqlalchemy import select

from blinder.bus import FRAMES_KEPT, FRAMES_READY, Bus, Message
from blinder.db.models import Frame
from blinder.db.session import Database
from blinder.logs import get_logger
from blinder.metrics import WORKER_FRAMES, WORKER_SECONDS
from blinder.storage.images import ImageStore
from blinder.telemetry import span
from blinder.vision.quality import Image

log = get_logger(__name__)


class FrameWorker(ABC):
    kind: ClassVar[str]  # "ocr" | "objects" | "embed"

    def __init__(self, db: Database, images: ImageStore, bus: Bus) -> None:
        self.db = db
        self.images = images
        self.bus = bus
        self.processed = 0
        self.failed = 0
        self._avg_ms = 0.0

    @property
    def name(self) -> str:
        return f"worker-{self.kind}"

    @abstractmethod
    async def setup(self) -> None:
        """Load the model (slow, done once)."""

    @abstractmethod
    async def process(self, image: Image, message: Message) -> dict[str, Any]:
        """Run the model on one frame; return the frame columns to update."""

    async def after_commit(self, frame_id: uuid.UUID, exists: bool) -> None:  # noqa: B027 - optional hook
        """Hook: e.g. the embed worker removes its vector if the frame was deleted meanwhile."""

    async def handle(self, message: Message) -> None:
        frame_id = uuid.UUID(message["frame_id"])
        data = await self.images.get(message["image_key"])
        if data is None:
            WORKER_FRAMES.labels(worker=self.kind, outcome="gone").inc()
            return  # deleted by the retention job before we got to it
        image = cv2.imdecode(np.frombuffer(data, dtype=np.uint8), cv2.IMREAD_COLOR)
        if image is None:
            WORKER_FRAMES.labels(worker=self.kind, outcome="bad_image").inc()
            return

        started = time.perf_counter()
        try:
            with span(f"worker.{self.kind}", frame_id=str(frame_id)):
                updates = await self.process(image, message)
        except Exception:
            self.failed += 1
            WORKER_FRAMES.labels(worker=self.kind, outcome="error").inc()
            log.exception("worker.process_failed", worker=self.kind, frame_id=str(frame_id))
            updates = {}  # still mark it done, so the frame becomes "ready" (without this result)
        elapsed = time.perf_counter() - started
        WORKER_SECONDS.labels(worker=self.kind).observe(elapsed)
        self._avg_ms = 0.9 * self._avg_ms + 0.1 * elapsed * 1000 if self.processed else elapsed * 1000

        ready = await self.mark_done(frame_id, updates)
        await self.after_commit(frame_id, ready is not None)
        if ready is None:
            WORKER_FRAMES.labels(worker=self.kind, outcome="gone").inc()
            return
        self.processed += 1
        WORKER_FRAMES.labels(worker=self.kind, outcome="ok").inc()
        if ready:
            await self.bus.publish(FRAMES_READY, {"frame_id": str(frame_id)}, key=str(frame_id))

    async def mark_done(self, frame_id: uuid.UUID, updates: dict[str, Any]) -> bool | None:
        """Save results + this worker's done flag. Returns True if this call made the frame ready,
        False if other workers are still busy, None if the frame no longer exists.

        The row is locked (SELECT ... FOR UPDATE), so when two workers finish at the same
        moment exactly one of them sees all three flags set and publishes frames.ready.
        """
        async with self.db.session() as s:
            frame = (
                await s.execute(select(Frame).where(Frame.id == frame_id).with_for_update())
            ).scalar_one_or_none()
            if frame is None:
                return None
            for column, value in updates.items():
                setattr(frame, column, value)
            setattr(frame, f"{self.kind}_done", True)
            if frame.ocr_done and frame.objects_done and frame.embed_done and frame.ready_at is None:
                frame.ready_at = datetime.now(UTC)
                return True
            return False

    def status(self) -> dict[str, Any]:
        return {"processed": self.processed, "failed": self.failed, "avg_ms": round(self._avg_ms, 1)}

    async def heartbeat_loop(self) -> None:
        while True:
            try:
                await self.db.heartbeat(self.name, self.status())
            except Exception:
                log.warning("worker.heartbeat_failed", worker=self.kind)
            await asyncio.sleep(5)

    async def run(self) -> None:
        """Run forever: consume frames.kept in this worker's own consumer group."""
        await self.setup()
        log.info("worker.ready", worker=self.kind)
        heartbeat = asyncio.create_task(self.heartbeat_loop())
        try:
            await self.bus.consume(FRAMES_KEPT, f"worker-{self.kind}", self.handle)
        finally:
            heartbeat.cancel()
