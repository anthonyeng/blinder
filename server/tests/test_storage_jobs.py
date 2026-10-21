"""Hybrid search, the workers' "ready" handshake, ingest storage and the retention job."""

from __future__ import annotations

import uuid
from datetime import UTC, datetime, timedelta
from typing import Any

import cv2
import numpy as np
import pytest
from sqlalchemy import func, select

from blinder.ask.intent import analyze_question
from blinder.ask.timewords import parse_time_window
from blinder.bus import FRAMES_DELETED, FRAMES_KEPT, FRAMES_READY
from blinder.cleanup.retention import RetentionJob
from blinder.db.models import Frame
from blinder.workers.base import FrameWorker

pytestmark = pytest.mark.integration


async def search(services: Any, question: str, language: str = "en") -> Any:
    analysis = analyze_question(question)
    window = parse_time_window(question, language, datetime.now(UTC), services.settings.retention_seconds)  # type: ignore[arg-type]
    return await services.retriever.search(analysis, window)


# ---------------------------------------------------------------- search
async def test_full_text_search_finds_ocr_words_accent_insensitive(services: Any, make_frame: Any) -> None:
    target = await make_frame(seconds_ago=40, ocr_text="Pharmacié du Centre", ocr_confidence=0.9)
    await make_frame(seconds_ago=5, ocr_text="BOULANGERIE", ocr_confidence=0.9)
    result = await search(services, "Did I pass a pharmacie earlier?")
    assert result.best.frame.id == target
    assert result.best.signals.text_match == 1.0


async def test_trigram_survives_ocr_spelling_errors(services: Any, make_frame: Any) -> None:
    target = await make_frame(seconds_ago=40, ocr_text="PHARMACV OUVERTE", ocr_confidence=0.7)
    await make_frame(seconds_ago=5, ocr_text="EXIT", ocr_confidence=0.9)
    result = await search(services, "Did I pass a pharmacy earlier?")
    assert result.best.frame.id == target


async def test_meaning_search_finds_the_door(services: Any, make_frame: Any) -> None:
    door = await make_frame(seconds_ago=30, label="door")
    await make_frame(seconds_ago=2, label="tree")
    result = await search(services, "Did I pass a door earlier?")
    assert result.best.frame.id == door and result.best.signals.semantic > 0.5


async def test_time_window_excludes_older_frames(services: Any, make_frame: Any) -> None:
    await make_frame(seconds_ago=60)
    result = await search(services, "What's in front of me?")
    assert result.frames == []  # "now" = last 8 s


async def test_top3_at_most(services: Any, make_frame: Any) -> None:
    for i in range(6):
        await make_frame(seconds_ago=1 + i)
    result = await search(services, "What's in front of me?")
    assert len(result.frames) == 3 and result.candidates == 6


# ---------------------------------------------------------------- workers
class _FakeWorker(FrameWorker):
    def __init__(self, kind: str, *args: Any) -> None:
        self.kind = kind  # type: ignore[misc]
        super().__init__(*args)

    async def setup(self) -> None:
        return None

    async def process(self, image: Any, message: Any) -> dict[str, Any]:
        return {"ocr_text": "HELLO", "ocr_confidence": 0.9} if self.kind == "ocr" else {}


async def _kept_frame(services: Any) -> dict[str, Any]:
    img = np.full((480, 640, 3), 120, np.uint8)
    cv2.putText(img, "HELLO", (50, 240), cv2.FONT_HERSHEY_SIMPLEX, 3, (255, 255, 255), 5)
    frame_id = uuid.uuid4()
    key = f"t/{frame_id}.jpg"
    await services.images.put(key, cv2.imencode(".jpg", img)[1].tobytes())
    async with services.db.session() as s:
        s.add(
            Frame(
                id=frame_id,
                session_id="t",
                captured_at=datetime.now(UTC),
                image_key=key,
                width=640,
                height=480,
                sharpness=200,
                brightness=0.5,
                novelty=0.5,
            )
        )
    return {
        "frame_id": str(frame_id),
        "image_key": key,
        "captured_at": datetime.now(UTC).isoformat(),
        "session_id": "t",
    }


async def test_exactly_one_worker_publishes_ready(services: Any, monkeypatch: pytest.MonkeyPatch) -> None:
    published: list[tuple[str, dict[str, Any]]] = []

    async def capture(topic: str, message: dict[str, Any], key: str | None = None) -> None:
        published.append((topic, message))

    monkeypatch.setattr(services.bus, "publish", capture)
    msg = await _kept_frame(services)
    workers = [
        _FakeWorker(k, services.db, services.images, services.bus) for k in ("ocr", "objects", "embed")
    ]
    import asyncio

    await asyncio.gather(*(w.handle(msg) for w in workers))
    ready = [m for t, m in published if t == FRAMES_READY]
    assert ready == [{"frame_id": msg["frame_id"]}]
    async with services.db.session() as s:
        frame = (await s.execute(select(Frame).where(Frame.id == uuid.UUID(msg["frame_id"])))).scalar_one()
    assert frame.ready_at is not None and frame.ocr_text == "HELLO"


async def test_worker_skips_a_frame_deleted_meanwhile(services: Any) -> None:
    msg = await _kept_frame(services)
    async with services.db.session() as s:
        await s.execute(Frame.__table__.delete())
    worker = _FakeWorker("ocr", services.db, services.images, services.bus)
    await worker.handle(msg)  # must not raise
    assert worker.processed == 0


# ---------------------------------------------------------------- ingest
async def test_ingest_stores_jpeg_row_and_kafka_message(
    services: Any, monkeypatch: pytest.MonkeyPatch
) -> None:
    from tests.test_vision import scene

    published: list[tuple[str, dict[str, Any]]] = []

    async def capture(topic: str, message: dict[str, Any], key: str | None = None) -> None:
        published.append((topic, message))

    monkeypatch.setattr(services.bus, "publish", capture)
    t0 = datetime.now(UTC)
    await services.ingest.offer(scene(1), t0, "s1", source="http")
    _, stored = await services.ingest.offer(scene(2), t0 + timedelta(seconds=1.2), "s1", source="http")
    assert stored is not None
    async with services.db.session() as s:
        frame = (await s.execute(select(Frame).where(Frame.id == stored))).scalar_one()
    data = await services.images.get(frame.image_key)
    assert data is not None and data[:3] == b"\xff\xd8\xff"
    assert published[0][0] == FRAMES_KEPT and published[0][1]["frame_id"] == str(stored)


# ---------------------------------------------------------------- retention
async def test_retention_deletes_from_all_three_stores_together(
    services: Any, make_frame: Any, monkeypatch: pytest.MonkeyPatch
) -> None:
    published: list[tuple[str, dict[str, Any]]] = []

    async def capture(topic: str, message: dict[str, Any], key: str | None = None) -> None:
        published.append((topic, message))

    monkeypatch.setattr(services.bus, "publish", capture)
    old = await make_frame(seconds_ago=700)  # older than the 600 s retention
    fresh = await make_frame(seconds_ago=10)
    async with services.db.session() as s:
        old_key = (await s.execute(select(Frame.image_key).where(Frame.id == old))).scalar_one()

    job = RetentionJob(services.settings, services.db, services.images, services.vectors, services.bus)
    assert await job.run_once() == 1

    async with services.db.session() as s:
        remaining = (await s.execute(select(Frame.id))).scalars().all()
    assert remaining == [fresh]
    assert await services.images.get(old_key) is None
    assert await services.vectors.count() == 1
    assert (FRAMES_DELETED, {"ids": [str(old)]}) in published


async def test_retention_window_is_configurable(services: Any, make_frame: Any) -> None:
    await make_frame(seconds_ago=40)
    services.settings.retention_seconds = 30
    job = RetentionJob(services.settings, services.db, services.images, services.vectors, services.bus)
    assert await job.run_once() == 1
    async with services.db.session() as s:
        assert (await s.execute(select(func.count()).select_from(Frame))).scalar_one() == 0


async def test_delete_all(services: Any, make_frame: Any) -> None:
    for i in range(3):
        await make_frame(seconds_ago=i)
    job = RetentionJob(services.settings, services.db, services.images, services.vectors, services.bus)
    assert await job.run_once(delete_all=True) == 3


async def test_retention_works_before_anything_was_embedded(settings: Any, db: Any, tmp_path: Any) -> None:
    """Fresh install: the Qdrant collection does not exist yet, cleanup must still delete rows/images."""
    from blinder.bus.memory import MemoryBus
    from blinder.db.models import Frame
    from blinder.storage.images import LocalImageStore
    from blinder.storage.vectors import VectorStore

    images = LocalImageStore(tmp_path / "img")
    await images.ensure_ready()
    await images.put("old.jpg", b"\xff\xd8\xff")
    vectors = VectorStore(None, tmp_path / "fresh-qdrant")  # no collection created
    async with db.session() as s:
        s.add(
            Frame(
                session_id="x",
                captured_at=datetime.now(UTC) - timedelta(seconds=900),
                image_key="old.jpg",
                width=1,
                height=1,
                sharpness=1,
                brightness=0.5,
                novelty=0.1,
            )
        )
    job = RetentionJob(settings, db, images, vectors, MemoryBus())
    assert await job.run_once() == 1
    assert await images.get("old.jpg") is None
    await vectors.close()
