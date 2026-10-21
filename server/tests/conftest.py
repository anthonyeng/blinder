"""Shared test fixtures.

Unit tests need nothing running. Tests marked `integration` need PostgreSQL (and use an
embedded Qdrant + local image folder + in-process bus), e.g. `make infra` locally or the
service containers in CI. They run against a separate `blinder_test` database.
"""

from __future__ import annotations

import asyncio
import hashlib
import math
import os
import uuid
from collections.abc import AsyncIterator, Callable, Iterator
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

import pytest
from pydantic import SecretStr

from blinder.config import Settings

TEST_DB = "blinder_test"


def _base_url() -> str:
    return os.environ.get("DATABASE_URL", "postgresql+asyncpg://blinder:blinder@localhost:55435/blinder")


def _test_url() -> str:
    base = _base_url()
    return base.rsplit("/", 1)[0] + f"/{TEST_DB}"


@pytest.fixture
def settings(tmp_path: Path) -> Settings:
    return Settings(
        _env_file=None,  # type: ignore[call-arg]
        mode="full",
        database_url=_test_url(),
        qdrant_url=None,
        storage_backend="local",
        data_dir=tmp_path,
        anthropic_api_key=SecretStr("test-key"),
        elevenlabs_api_key=SecretStr("test-key"),
        dashboard_password=SecretStr("pw-for-tests"),
        session_secret=SecretStr("s" * 64),
        livekit_api_secret=SecretStr("l" * 40),
        retention_seconds=600,
        confidence_threshold=0.45,
        otel_exporter_otlp_endpoint=None,
    )


# ---------------------------------------------------------------- database (integration)
@pytest.fixture(scope="session")
def _migrated_db() -> str:
    """Create blinder_test (fresh) and run the Alembic migrations once per test session."""
    import asyncpg

    async def recreate() -> None:
        base = _base_url().replace("postgresql+asyncpg://", "postgresql://")
        conn = await asyncpg.connect(base)
        try:
            await conn.execute(f"DROP DATABASE IF EXISTS {TEST_DB} WITH (FORCE)")
            await conn.execute(f"CREATE DATABASE {TEST_DB}")
        finally:
            await conn.close()

    try:
        asyncio.run(recreate())
    except (OSError, asyncpg.PostgresError) as exc:  # pragma: no cover - depends on the machine
        pytest.skip(f"PostgreSQL not reachable ({exc}); run `make infra`")

    from alembic.config import Config

    from alembic import command

    server_dir = Path(__file__).resolve().parents[1]
    config = Config(str(server_dir / "alembic.ini"))
    config.set_main_option("script_location", str(server_dir / "alembic"))
    config.attributes["database_url"] = _test_url()
    command.upgrade(config, "head")
    return _test_url()


@pytest.fixture
async def db(_migrated_db: str) -> AsyncIterator[Any]:
    from blinder.db.session import Database

    database = Database(_migrated_db, pool_size=2)
    async with database.engine.begin() as conn:
        await conn.exec_driver_sql(
            "TRUNCATE frames, questions, devices, pairing_codes, alerts, feedback, heartbeats CASCADE"
        )
    yield database
    await database.close()


# ---------------------------------------------------------------- fakes
class FakeEmbedder:
    """Deterministic stand-in for SigLIP 2: words become directions in a small space.

    Images are 'embedded' from the label we stored for them in tests (see `image_label`),
    so a question about "door" matches frames labelled "door".
    """

    dim = 512
    device = "cpu"
    _filler = frozenset({"a", "an", "the", "of", "photo", "with", "and"})

    def __init__(self) -> None:
        self.image_label: dict[bytes, str] = {}

    def _vec(self, text: str) -> list[float]:
        v = [0.0] * self.dim
        for word in text.lower().split():
            if word in self._filler:
                continue
            h = int(hashlib.md5(word.encode()).hexdigest(), 16)  # noqa: S324 - not security
            v[h % self.dim] += 1.0
        norm = math.sqrt(sum(x * x for x in v)) or 1.0
        return [x / norm for x in v]

    def embed_text(self, text: str) -> list[float]:
        return self._vec(text.replace("a photo of", ""))

    def embed_image(self, rgb: Any) -> list[float]:
        return self._vec(self.image_label.get(bytes(rgb[0, 0]), "nothing"))

    def match_probability(self, cosine: float) -> float:
        return max(0.0, cosine)


class FakeLLM:
    """Replaces ClaudeClient: returns a scripted answer, records calls."""

    def __init__(self, answer: str = "A wooden door is ahead of you. There is a chair on your left.") -> None:
        self.answer = answer
        self.calls: list[dict[str, Any]] = []
        self.fail: Exception | None = None
        self.available = True

    async def produce_answer(
        self,
        *,
        model: str,
        system: str,
        content: list[dict[str, Any]],
        sink: Callable[[str], None],
        result: Any,
        max_tokens: int = 400,
    ) -> None:
        self.calls.append({"model": model, "content": content})
        if self.fail:
            raise self.fail
        for word in self.answer.split(" "):
            delta = word + " "
            result.text += delta
            sink(delta)
            await asyncio.sleep(0)
        result.first_token_ms = 1.0
        result.usage = {"input": 10, "output": 5, "cache_read": 0, "cache_write": 0}

    async def json_task(self, **_: Any) -> dict[str, Any] | None:
        return None


class FakeTTS:
    available = True

    def __init__(self) -> None:
        self.spoken: list[str] = []
        self.fail_after: int | None = None

    async def stream_pcm(self, text: str, language: str) -> AsyncIterator[bytes]:
        if self.fail_after is not None and len(self.spoken) >= self.fail_after:
            raise RuntimeError("tts down")
        self.spoken.append(text)
        yield b"\x01\x00" * 4000
        yield b"\x02\x00" * 4000

    async def cached_phrase(self, key: str, language: str) -> bytes:
        return b"\x03\x00" * 3000

    async def warm_cache(self) -> None:
        return None

    async def transcribe(self, audio: bytes, filename: str, content_type: str, language: str | None) -> str:
        return "what is in front of me"

    async def close(self) -> None:
        return None


@pytest.fixture
def fake_embedder() -> FakeEmbedder:
    return FakeEmbedder()


@pytest.fixture
def fake_llm() -> FakeLLM:
    return FakeLLM()


@pytest.fixture
def fake_tts() -> FakeTTS:
    return FakeTTS()


@pytest.fixture
async def services(
    settings: Settings, db: Any, fake_embedder: FakeEmbedder, fake_llm: FakeLLM, fake_tts: FakeTTS
) -> AsyncIterator[Any]:
    """Real Postgres + embedded Qdrant + local images + in-process bus; fake AI services."""
    from blinder.api.services import Services
    from blinder.ask.pipeline import AskPipeline
    from blinder.ask.safety import default_filter
    from blinder.ask.search import Retriever
    from blinder.bus.memory import MemoryBus
    from blinder.ingest.service import IngestService
    from blinder.storage.images import LocalImageStore
    from blinder.storage.vectors import VectorStore

    images = LocalImageStore(settings.data_dir / "images")
    await images.ensure_ready()
    vectors = VectorStore(None, settings.data_dir / f"qdrant-{uuid.uuid4().hex[:6]}")
    await vectors.ensure_collection(fake_embedder.dim)
    bus = MemoryBus()
    retriever = Retriever(db, vectors, fake_embedder)
    pipeline = AskPipeline(settings, db, retriever, images, fake_llm, fake_tts, bus, default_filter())  # type: ignore[arg-type]
    ingest = IngestService(settings, db, images, bus, None)
    svc = Services(
        settings,
        db,
        images,
        vectors,
        bus,
        fake_llm,
        fake_tts,
        default_filter(),
        retriever,
        pipeline,  # type: ignore[arg-type]
        ingest,
        embedder=fake_embedder,
    )
    yield svc
    await vectors.close()


# ---------------------------------------------------------------- helpers
@pytest.fixture
def make_frame(services: Any) -> Callable[..., Any]:
    """Insert a ready frame (row + image file + vector) directly, bypassing the picker."""
    import numpy as np

    from blinder.db.models import Frame

    async def _make(
        seconds_ago: float = 5,
        ocr_text: str = "",
        ocr_confidence: float | None = None,
        objects: list[dict[str, Any]] | None = None,
        label: str = "nothing",
        sharpness: float = 250.0,
        brightness: float = 0.5,
    ) -> uuid.UUID:
        frame_id = uuid.uuid4()
        captured = datetime.now(UTC) - timedelta(seconds=seconds_ago)
        key = f"test/{frame_id}.jpg"
        await services.images.put(key, _tiny_jpeg())
        async with services.db.session() as s:
            s.add(
                Frame(
                    id=frame_id,
                    session_id="test",
                    captured_at=captured,
                    image_key=key,
                    width=64,
                    height=48,
                    ocr_text=ocr_text,
                    ocr_confidence=ocr_confidence,
                    ocr_lines=[],
                    objects=objects or [],
                    sharpness=sharpness,
                    brightness=brightness,
                    novelty=0.3,
                    informativeness=0.1,
                    ocr_done=True,
                    objects_done=True,
                    embed_done=True,
                    ready_at=captured,
                )
            )
        await services.vectors.upsert(frame_id, services.embedder._vec(label), captured, "test")
        return frame_id

    _ = np
    return _make


def _tiny_jpeg() -> bytes:
    import io

    from PIL import Image

    buffer = io.BytesIO()
    Image.new("RGB", (64, 48), (120, 90, 60)).save(buffer, format="JPEG")
    return buffer.getvalue()


@pytest.fixture
def anyio_backend() -> str:
    return "asyncio"


@pytest.fixture(autouse=True)
def _no_real_network(monkeypatch: pytest.MonkeyPatch) -> Iterator[None]:
    """Unit/integration tests must never call Anthropic or ElevenLabs for real."""
    monkeypatch.delenv("ANTHROPIC_API_KEY", raising=False)
    monkeypatch.delenv("ELEVENLABS_API_KEY", raising=False)
    yield
