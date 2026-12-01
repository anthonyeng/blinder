"""Hard rule 5: delete old frames automatically, from all three stores, in ONE job.

Every CLEANUP_INTERVAL_SECONDS (default 30 s), frames older than RETENTION_SECONDS
(default 600 s = 10 minutes) are removed, in batches, in this order:
    Qdrant vectors -> MinIO images -> PostgreSQL rows (last, so a crash halfway is
    simply finished by the next run), then "frames.deleted" tells the dashboards.
Extra sweeps catch orphans: vectors by time, images by age, and old alerts and
question history (QUESTION_RETENTION_DAYS). Danger alerts are different: their rows stay, and
their snapshots (`danger/...`, never touched by the frame sweeps) go after DANGER_SNAPSHOT_DAYS.
"""

from __future__ import annotations

import asyncio
import time
from datetime import UTC, datetime, timedelta

from sqlalchemy import delete, func, select, update

from blinder.bus import FRAMES_DELETED, Bus
from blinder.config import Settings
from blinder.db.models import Alert, DangerAlert, Frame, Question
from blinder.db.session import Database
from blinder.logs import get_logger
from blinder.metrics import CLEANUP_DELETED, CLEANUP_SECONDS, OLDEST_FRAME_AGE, STORED_FRAMES
from blinder.storage.images import ImageStore
from blinder.storage.vectors import VectorStore

log = get_logger(__name__)

BATCH = 500
ORPHAN_SWEEP_EVERY = 10  # runs
DANGER_SNAPSHOT_DAYS = 7  # danger-alert snapshots; the alert rows themselves stay


class RetentionJob:
    def __init__(
        self, settings: Settings, db: Database, images: ImageStore, vectors: VectorStore | None, bus: Bus
    ) -> None:
        self.settings = settings
        self.db = db
        self.images = images
        self.vectors = vectors
        self.bus = bus
        self.runs = 0

    async def run_once(self, now: datetime | None = None, delete_all: bool = False) -> int:
        started = time.perf_counter()
        now = now or datetime.now(UTC)
        cutoff = (
            now + timedelta(days=1)
            if delete_all
            else now - timedelta(seconds=self.settings.retention_seconds)
        )
        deleted = 0

        while True:
            async with self.db.session() as s:
                rows = (
                    await s.execute(
                        select(Frame.id, Frame.image_key)
                        .where(Frame.captured_at < cutoff)
                        .order_by(Frame.captured_at)
                        .limit(BATCH)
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

        # Orphan sweeps (things whose row is already gone)
        if self.vectors is not None:
            await self.vectors.delete_older_than(cutoff)
        self.runs += 1
        if delete_all or self.runs % ORPHAN_SWEEP_EVERY == 1:
            await self.images.delete_older_than(cutoff - timedelta(seconds=60))

        await self.delete_old_danger_snapshots(now)

        async with self.db.session() as s:
            await s.execute(delete(Alert).where(Alert.at < cutoff))
            await s.execute(
                delete(Question).where(
                    Question.asked_at < now - timedelta(days=self.settings.question_retention_days)
                )
            )
            count, oldest = (await s.execute(select(func.count(), func.min(Frame.captured_at)))).one()

        STORED_FRAMES.set(count)
        OLDEST_FRAME_AGE.set((now - oldest).total_seconds() if oldest else 0)
        CLEANUP_DELETED.inc(deleted)
        CLEANUP_SECONDS.observe(time.perf_counter() - started)
        await self.db.heartbeat("cleanup", {"at": now.isoformat(), "deleted": deleted, "stored": count})
        if deleted:
            log.info("cleanup.deleted", frames=deleted, cutoff=cutoff.isoformat())
        return deleted

    async def delete_old_danger_snapshots(self, now: datetime) -> int:
        """Snapshots of danger alerts older than DANGER_SNAPSHOT_DAYS: image deleted, snapshot_key
        cleared, the row kept (the family's history still says what happened)."""
        cutoff = now - timedelta(days=DANGER_SNAPSHOT_DAYS)
        removed = 0
        while True:
            async with self.db.session() as s:
                rows = (
                    await s.execute(
                        select(DangerAlert.id, DangerAlert.snapshot_key)
                        .where(DangerAlert.snapshot_key.is_not(None), DangerAlert.created_at < cutoff)
                        .limit(BATCH)
                    )
                ).all()
            if not rows:
                break
            await self.images.delete_many([r.snapshot_key for r in rows])
            async with self.db.session() as s:
                await s.execute(
                    update(DangerAlert)
                    .where(DangerAlert.id.in_([r.id for r in rows]))
                    .values(snapshot_key=None)
                )
            removed += len(rows)
        if removed:
            log.info("cleanup.danger_snapshots", removed=removed)
        return removed

    async def loop(self) -> None:
        while True:
            try:
                await self.run_once()
            except asyncio.CancelledError:
                raise
            except Exception:
                log.exception("cleanup.failed")
            await asyncio.sleep(self.settings.cleanup_interval_seconds)
