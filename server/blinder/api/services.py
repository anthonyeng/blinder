"""Everything the API process needs, created once at startup.

Full mode: talks to Postgres, Qdrant, MinIO, Redpanda; ingest/workers/cleanup are
separate processes. Lite mode: the same objects, but the bus is in-process, Qdrant is
embedded, images are files, and the workers + cleanup run inside this process.
"""

from __future__ import annotations

import asyncio
from dataclasses import dataclass, field
from typing import TYPE_CHECKING, Any

from blinder.accounts.apple import AppleVerifier
from blinder.accounts.service import AccountService
from blinder.api.security import RateLimiter
from blinder.ask.llm import ClaudeClient
from blinder.ask.pipeline import AskPipeline
from blinder.ask.safety import SafetyFilter, default_filter
from blinder.ask.search import FrameSearch, Retriever
from blinder.ask.timepick import TimeRetriever
from blinder.bus import Bus, create_bus
from blinder.config import Settings
from blinder.db.session import Database
from blinder.family.service import FamilyService
from blinder.ingest.service import IngestService
from blinder.logs import get_logger
from blinder.scene import SceneWatcher
from blinder.storage.images import ImageStore, create_image_store
from blinder.tts.elevenlabs import ElevenLabs

if TYPE_CHECKING:  # qdrant_client is not imported at all in cloud mode (no vector store)
    from blinder.storage.vectors import VectorStore

log = get_logger(__name__)


@dataclass
class Services:
    settings: Settings
    db: Database
    images: ImageStore
    vectors: VectorStore | None
    bus: Bus
    llm: ClaudeClient
    tts: ElevenLabs
    safety: SafetyFilter
    retriever: FrameSearch
    pipeline: AskPipeline
    ingest: IngestService
    limiter: RateLimiter = field(default_factory=RateLimiter)
    embedder: Any = None
    embedder_ready: asyncio.Event = field(default_factory=asyncio.Event)
    background: list[asyncio.Task[Any]] = field(default_factory=list)
    lite_workers: list[Any] = field(default_factory=list)
    apple_verifier: AppleVerifier | None = None  # tests pass one that trusts their own keys
    accounts: AccountService = field(init=False)
    family: FamilyService = field(init=False)
    apple: AppleVerifier = field(init=False)
    scene: SceneWatcher = field(init=False)

    def __post_init__(self) -> None:
        self.accounts = AccountService(self.settings, self.db, self.images, self.vectors, self.bus)
        self.family = FamilyService(self.db)
        self.scene = SceneWatcher(self.settings, self.db, self.images, self.llm, self.bus, self.safety)
        self.apple = self.apple_verifier or AppleVerifier(self.settings.apple_audiences)


def build_services(settings: Settings) -> Services:
    db = Database(settings.database_url)
    images = create_image_store(settings)
    vectors = _vector_store(settings)
    bus = create_bus(settings)
    llm = ClaudeClient(settings)
    tts = ElevenLabs(settings)
    safety = default_filter()
    retriever: FrameSearch = (
        TimeRetriever(db)  # cloud: no models, frames picked by time and intent
        if settings.models_off
        else Retriever(db, vectors, embedder=None)  # embedder attached once loaded
    )
    pipeline = AskPipeline(settings, db, retriever, images, llm, tts, bus, safety)
    faces = _face_blurrer(settings)
    ingest = IngestService(settings, db, images, bus, faces)
    return Services(settings, db, images, vectors, bus, llm, tts, safety, retriever, pipeline, ingest)


def _vector_store(settings: Settings) -> VectorStore | None:
    if settings.models_off:
        return None  # cloud mode: no embeddings, so no Qdrant
    from blinder.storage.vectors import create_vector_store

    return create_vector_store(settings)


def _face_blurrer(settings: Settings) -> Any:
    try:
        from blinder.vision.faces import FaceBlurrer

        return FaceBlurrer.for_server(settings)
    except Exception:  # OpenCV build without the objdetect module, missing model file, ...
        log.exception("faces.guard_unavailable")
        return None
