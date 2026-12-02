"""The ingest keeps running when one frame cannot be stored (storage, database or face guard
down): the failure is logged and the next tick, and the other phones, carry on."""

from __future__ import annotations

import asyncio
import uuid
from datetime import UTC, datetime
from typing import Any

import pytest
from structlog.testing import capture_logs

from blinder.cli import tick_forever
from blinder.ingest.service import IngestService


async def test_the_ticker_survives_a_failing_tick() -> None:
    calls = 0
    enough = asyncio.Event()

    async def tick() -> None:
        nonlocal calls
        calls += 1
        if calls <= 2:
            raise RuntimeError("MinIO is down")
        if calls >= 4:
            enough.set()

    with capture_logs() as logs:
        task = asyncio.create_task(tick_forever(tick, every=0))
        await asyncio.wait_for(enough.wait(), timeout=5)
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
    assert calls >= 4
    assert [e["event"] for e in logs if e["log_level"] == "error"] == ["ingest.tick_failed"] * 2


class _Picker:
    def __init__(self, captured_at: datetime) -> None:
        self.candidate: Any = type("Candidate", (), {"captured_at": captured_at})()

    def flush(self, now: datetime) -> Any:
        kept, self.candidate = self.candidate, None
        return kept


async def test_one_phone_failing_to_store_does_not_stop_the_others(settings: Any) -> None:
    ingest = IngestService(settings, None, None, None, None)  # type: ignore[arg-type]
    broken, fine = (uuid.uuid4(), "s-1"), (uuid.uuid4(), "s-2")
    now = datetime.now(UTC)
    ingest._pickers = {broken: _Picker(now), fine: _Picker(now)}  # type: ignore[dict-item]
    stored: list[tuple[uuid.UUID, str]] = []

    async def store(cand: Any, stream: tuple[uuid.UUID, str], source: str) -> uuid.UUID:
        if stream == broken:
            raise OSError("database connection lost")
        stored.append(stream)
        return uuid.uuid4()

    ingest._store = store  # type: ignore[method-assign]
    with capture_logs() as logs:
        await ingest.tick()  # does not raise
    assert stored == [fine]
    failure = next(e for e in logs if e["event"] == "ingest.store_failed")
    assert failure["user_id"] == str(broken[0]) and failure["session_id"] == "s-1"
    assert failure["source"] == "livekit"
