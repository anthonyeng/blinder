"""The ingest keeps running when one frame cannot be stored (storage, database or face guard
down): the failure is logged and the next tick, and the other phones, carry on."""

from __future__ import annotations

import asyncio
import uuid
from datetime import UTC, datetime
from typing import Any

import pytest

from blinder import cli
from blinder.cli import tick_forever
from blinder.ingest import service as ingest_module
from blinder.ingest.service import IngestService


class _Log:
    """Records log calls (structlog's capture_logs misses loggers cached by earlier tests)."""

    def __init__(self) -> None:
        self.events: list[tuple[str, str, dict[str, Any]]] = []

    def __getattr__(self, level: str) -> Any:
        return lambda event, **kw: self.events.append((level, event, kw))


async def test_the_ticker_survives_a_failing_tick(monkeypatch: pytest.MonkeyPatch) -> None:
    log = _Log()
    monkeypatch.setattr(cli, "get_logger", lambda _name: log)
    calls = 0
    enough = asyncio.Event()

    async def tick() -> None:
        nonlocal calls
        calls += 1
        if calls <= 2:
            raise RuntimeError("MinIO is down")
        if calls >= 4:
            enough.set()

    task = asyncio.create_task(tick_forever(tick, every=0))
    await asyncio.wait_for(enough.wait(), timeout=5)
    task.cancel()
    with pytest.raises(asyncio.CancelledError):
        await task
    assert calls >= 4
    assert [(level, event) for level, event, _ in log.events] == [("exception", "ingest.tick_failed")] * 2


class _Picker:
    def __init__(self, captured_at: datetime) -> None:
        self.candidate: Any = type("Candidate", (), {"captured_at": captured_at})()

    def flush(self, now: datetime) -> Any:
        kept, self.candidate = self.candidate, None
        return kept


async def test_one_phone_failing_to_store_does_not_stop_the_others(
    settings: Any, monkeypatch: pytest.MonkeyPatch
) -> None:
    log = _Log()
    monkeypatch.setattr(ingest_module, "log", log)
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
    await ingest.tick()  # does not raise
    assert stored == [fine]
    [(level, event, failure)] = log.events
    assert (level, event) == ("exception", "ingest.store_failed")
    assert failure["user_id"] == str(broken[0]) and failure["session_id"] == "s-1"
    assert failure["source"] == "livekit"
