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
from tests.conftest import TEST_ACCOUNT

pytestmark = pytest.mark.integration


async def search(
    services: Any, question: str, language: str = "en", user_id: uuid.UUID = TEST_ACCOUNT
) -> Any:
    analysis = analyze_question(question)
    window = parse_time_window(question, language, datetime.now(UTC), services.settings.retention_seconds)  # type: ignore[arg-type]
    return await services.retriever.search(analysis, window, user_id)


async def _other_account(services: Any) -> uuid.UUID:
    from blinder.db.models import User

    other = uuid.uuid4()
    async with services.db.session() as s:
        s.add(
            User(id=other, email=f"{other.hex[:8]}@blinder.local", plan="free", created_at=datetime.now(UTC))
        )
    return other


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


async def test_search_never_crosses_accounts(services: Any, make_frame: Any) -> None:
    other = await _other_account(services)
    mine = await make_frame(seconds_ago=20, ocr_text="PHARMACIE", ocr_confidence=0.9, label="door")
    theirs = await make_frame(
        seconds_ago=10, ocr_text="PHARMACIE", ocr_confidence=0.9, label="door", user_id=other
    )
    for user, expected in ((TEST_ACCOUNT, mine), (other, theirs)):
        result = await search(services, "Did I pass a pharmacie with a door earlier?", user_id=user)
        assert [r.frame.id for r in result.frames] == [expected] and result.candidates == 1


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
                user_id=TEST_ACCOUNT,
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
        "user_id": str(TEST_ACCOUNT),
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
    await services.ingest.offer(scene(1), t0, "s1", source="http", user_id=TEST_ACCOUNT)
    _, stored = await services.ingest.offer(
        scene(2), t0 + timedelta(seconds=1.2), "s1", source="http", user_id=TEST_ACCOUNT
    )
    assert stored is not None
    async with services.db.session() as s:
        frame = (await s.execute(select(Frame).where(Frame.id == stored))).scalar_one()
    data = await services.images.get(frame.image_key)
    assert data is not None and data[:3] == b"\xff\xd8\xff"
    assert frame.user_id == TEST_ACCOUNT and frame.image_key.startswith(f"u-{TEST_ACCOUNT}/")
    assert published[0][0] == FRAMES_KEPT and published[0][1]["frame_id"] == str(stored)
    assert published[0][1]["user_id"] == str(TEST_ACCOUNT)


async def test_two_phones_with_the_same_session_name_keep_separate_pickers(services: Any) -> None:
    from tests.test_vision import scene

    other = await _other_account(services)
    t0 = datetime.now(UTC)
    await services.ingest.offer(scene(1), t0, "s1", source="http", user_id=TEST_ACCOUNT)
    await services.ingest.offer(scene(2), t0, "s1", source="http", user_id=other)
    assert set(services.ingest._pickers) == {(TEST_ACCOUNT, "s1"), (other, "s1")}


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


# ---------------------------------------------------------------- deleting an account
async def test_deleting_an_account_removes_its_frames_from_all_three_stores(
    services: Any, make_frame: Any, monkeypatch: pytest.MonkeyPatch
) -> None:
    from blinder.db.models import Question, User

    published: list[tuple[str, dict[str, Any]]] = []

    async def capture(topic: str, message: dict[str, Any], key: str | None = None) -> None:
        published.append((topic, message))

    monkeypatch.setattr(services.bus, "publish", capture)
    other = await _other_account(services)
    mine = [await make_frame(seconds_ago=i) for i in range(3)]
    theirs = await make_frame(seconds_ago=1, user_id=other)
    await services.images.put(f"u-{TEST_ACCOUNT}/orphan/x.jpg", b"\xff\xd8\xff")  # row never written
    async with services.db.session() as s:
        keys = (await s.execute(select(Frame.image_key).where(Frame.user_id == TEST_ACCOUNT))).scalars().all()
        s.add(
            Question(
                user_id=TEST_ACCOUNT,
                asked_at=datetime.now(UTC),
                language="en",
                question="q",
                intent="describe",
                confidence=0.1,
                said_not_sure=True,
            )
        )

    deleted, _phones = await services.accounts.delete(TEST_ACCOUNT)

    assert deleted == 3
    async with services.db.session() as s:
        assert (await s.execute(select(Frame.id))).scalars().all() == [theirs]
        assert await s.get(User, TEST_ACCOUNT) is None
        assert (await s.execute(select(func.count()).select_from(Question))).scalar_one() == 0
    for key in [*keys, f"u-{TEST_ACCOUNT}/orphan/x.jpg"]:
        assert await services.images.get(key) is None
    assert await services.vectors.count() == 1  # only the other account's vector is left
    assert {i for t, m in published if t == FRAMES_DELETED for i in m["ids"]} == {str(i) for i in mine}


# ---------------------------------------------------------------- Qdrant restarting empty
async def test_everything_copes_when_qdrant_comes_back_empty(services: Any, make_frame: Any) -> None:
    """On AWS Qdrant keeps nothing on disk: after a restart the collection is simply gone."""
    await make_frame(seconds_ago=700)  # past the 10-minute retention
    door = await make_frame(seconds_ago=5, label="door")
    await services.vectors.client.delete_collection("frames")

    result = await search(services, "Did I pass a door earlier?")  # no meaning search, but no crash
    assert [r.frame.id for r in result.frames] == [door] and result.best.signals.semantic == 0.0

    job = RetentionJob(services.settings, services.db, services.images, services.vectors, services.bus)
    assert await job.run_once() == 1  # rule 5 still holds: the old row and image are deleted

    vector = services.embedder._vec("door")
    await services.vectors.upsert(uuid.uuid4(), vector, datetime.now(UTC), "t", TEST_ACCOUNT)
    assert await services.vectors.count() == 1  # the next frame recreated the collection


# ---------------------------------------------------------------------- danger alerts and verifier logs
async def test_danger_alerts_with_their_position_go_after_30_days(services: Any) -> None:
    from blinder.db.models import DangerAlert

    now = datetime.now(UTC)
    rows = {}
    for name, age in [("old", 31), ("recent", 29)]:
        key = f"danger/{TEST_ACCOUNT}/{name}.jpg"
        await services.images.put(key, b"\xff\xd8 jpeg")
        alert = DangerAlert(
            id=uuid.uuid4(),
            person_user_id=TEST_ACCOUNT,
            kind="sos",
            latitude=33.9,
            longitude=35.5,
            snapshot_key=key,
            created_at=now - timedelta(days=age),
        )
        rows[name] = (alert.id, key)
        async with services.db.session() as s:
            s.add(alert)
    job = RetentionJob(services.settings, services.db, services.images, services.vectors, services.bus)
    assert await job.delete_old_danger_alerts(now) == 1
    async with services.db.session() as s:
        assert await s.get(DangerAlert, rows["old"][0]) is None
        assert await s.get(DangerAlert, rows["recent"][0]) is not None
    assert await services.images.get(rows["old"][1]) is None

    services.settings.danger_alert_retention_days = 7  # configurable (DANGER_ALERT_RETENTION_DAYS)
    await job.run_once(now=now)
    async with services.db.session() as s:
        assert await s.get(DangerAlert, rows["recent"][0]) is None


def test_live_verifier_logs_go_after_7_days(tmp_path: Any) -> None:
    import os

    from blinder.cleanup.retention import VERIFIER_LOG_DIR, delete_old_live_corrections
    from blinder.verify.service import LOG_DIR

    assert VERIFIER_LOG_DIR == LOG_DIR  # the folder `blinder verify` writes to
    now = datetime(2026, 12, 2, 12, tzinfo=UTC)
    folder = tmp_path / "live_corrections"
    (folder / "crops").mkdir(parents=True)
    for day in ("2026-11-24", "2026-11-25", "2026-11-26", "2026-12-02"):
        (folder / f"{day}.jsonl").write_text("{}\n")
    old_crop, new_crop = folder / "crops" / "a.jpg", folder / "crops" / "b.jpg"
    for crop, age in [(old_crop, 8), (new_crop, 6)]:
        crop.write_bytes(b"jpeg")
        stamp = (now - timedelta(days=age)).timestamp()
        os.utime(crop, (stamp, stamp))

    assert delete_old_live_corrections(now, folder) == 2
    left = sorted(p.relative_to(folder).as_posix() for p in folder.rglob("*") if p.is_file())
    # 11-25's file was written until 11-26 00:00, less than 7 days before now: it stays.
    assert left == ["2026-11-25.jsonl", "2026-11-26.jsonl", "2026-12-02.jsonl", "crops/b.jpg"]
    assert delete_old_live_corrections(now, tmp_path / "missing") == 0
