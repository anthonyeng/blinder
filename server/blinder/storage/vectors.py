"""Qdrant vector search ("search by meaning").

Collection "frames": one point per kept frame. Point id = frame id, vector = SigLIP 2
image embedding (cosine), payload = {frame_id, user_id, captured_at (epoch seconds), session_id}.
Every search is filtered to one account (user_id) and a time window.
Full mode talks to the Qdrant server; lite mode uses Qdrant's embedded on-disk mode.

The collection may vanish at any moment: on AWS Qdrant keeps nothing on disk (frames only live
10 minutes anyway), so a restarted Qdrant is empty. Every operation copes: writing recreates the
collection, searching finds nothing, deleting has nothing to do. The cleanup job must never stop
deleting rows and images because Qdrant came back empty (rule 5).
"""

from __future__ import annotations

import uuid
from collections.abc import Awaitable
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

from qdrant_client import AsyncQdrantClient, models
from qdrant_client.http.exceptions import UnexpectedResponse

from blinder.config import Settings
from blinder.logs import get_logger

log = get_logger(__name__)

COLLECTION = "frames"


@dataclass(frozen=True)
class VectorHit:
    frame_id: uuid.UUID
    cosine: float


class VectorStore:
    def __init__(self, url: str | None, local_path: Path | None = None, api_key: str | None = None) -> None:
        self.embedded = not url
        if url:
            self.client = AsyncQdrantClient(url=url, api_key=api_key, timeout=10)
        else:
            assert local_path is not None, "lite mode needs a local path for embedded Qdrant"
            local_path.mkdir(parents=True, exist_ok=True)
            self.client = AsyncQdrantClient(path=str(local_path))

    async def ensure_collection(self, dim: int) -> None:
        if not await self.client.collection_exists(COLLECTION):
            await self.client.create_collection(
                COLLECTION, vectors_config=models.VectorParams(size=dim, distance=models.Distance.COSINE)
            )
        # Every search filters on the account and the time (embedded Qdrant has no payload indexes).
        # Creating an index that already exists is harmless, so collections from before accounts get one too.
        if not self.embedded:
            await self.client.create_payload_index(COLLECTION, "user_id", models.PayloadSchemaType.KEYWORD)
            await self.client.create_payload_index(COLLECTION, "captured_at", models.PayloadSchemaType.FLOAT)

    async def upsert(
        self,
        frame_id: uuid.UUID,
        vector: list[float],
        captured_at: datetime,
        session_id: str,
        user_id: uuid.UUID | None,
    ) -> None:
        point = models.PointStruct(
            id=str(frame_id),
            vector=vector,
            payload={
                "frame_id": str(frame_id),
                "user_id": str(user_id) if user_id else None,
                "captured_at": captured_at.timestamp(),
                "session_id": session_id,
            },
        )
        try:
            await self.client.upsert(COLLECTION, points=[point])
        except Exception as exc:
            if not _collection_missing(exc):
                raise
            log.warning("vectors.collection_recreated", reason="qdrant came back empty")
            await self.ensure_collection(len(vector))
            await self.client.upsert(COLLECTION, points=[point])

    async def search(
        self, vector: list[float], user_id: uuid.UUID, since: datetime, until: datetime, limit: int = 50
    ) -> list[VectorHit]:
        """The frames of ONE account inside the time window, closest in meaning first."""
        only_this_account_and_window = models.Filter(
            must=[
                _is_account(user_id),
                models.FieldCondition(
                    key="captured_at", range=models.Range(gte=since.timestamp(), lte=until.timestamp())
                ),
            ]
        )
        result = await _unless_missing(
            self.client.query_points(
                COLLECTION,
                query=vector,
                query_filter=only_this_account_and_window,
                limit=limit,
                with_payload=False,
            )
        )
        return [VectorHit(uuid.UUID(str(p.id)), float(p.score)) for p in result.points] if result else []

    async def get_vectors(self, frame_ids: list[uuid.UUID]) -> dict[uuid.UUID, list[float]]:
        """The stored image vectors of these frames (missing ones are left out)."""
        if not frame_ids:
            return {}
        points = await _unless_missing(
            self.client.retrieve(COLLECTION, ids=[str(i) for i in frame_ids], with_vectors=True)
        )
        out: dict[uuid.UUID, list[float]] = {}
        for point in points or []:
            if isinstance(point.vector, list):
                out[uuid.UUID(str(point.id))] = [float(x) for x in point.vector if isinstance(x, int | float)]
        return out

    async def delete(self, frame_ids: list[uuid.UUID]) -> None:
        if frame_ids:
            await _unless_missing(
                self.client.delete(
                    COLLECTION, points_selector=models.PointIdsList(points=[str(i) for i in frame_ids])
                )
            )

    async def delete_older_than(self, cutoff: datetime) -> None:
        """Also removes orphan points whose database row is already gone."""
        older = models.FieldCondition(key="captured_at", range=models.Range(lt=cutoff.timestamp()))
        await _unless_missing(
            self.client.delete(
                COLLECTION, points_selector=models.FilterSelector(filter=models.Filter(must=[older]))
            )
        )

    async def delete_for_user(self, user_id: uuid.UUID) -> None:
        """Every vector of one account (account deletion)."""
        await _unless_missing(
            self.client.delete(
                COLLECTION,
                points_selector=models.FilterSelector(filter=models.Filter(must=[_is_account(user_id)])),
            )
        )

    async def count(self) -> int:
        result = await _unless_missing(self.client.count(COLLECTION, exact=True))
        return int(result.count) if result else 0

    async def ping(self) -> bool:
        try:
            await self.client.get_collections()
            return True
        except Exception:
            return False

    async def close(self) -> None:
        await self.client.close()


def _collection_missing(exc: Exception) -> bool:
    """Qdrant says the collection does not exist: nothing embedded yet, or Qdrant restarted empty."""
    if isinstance(exc, UnexpectedResponse):  # Qdrant server
        return exc.status_code == 404
    return isinstance(exc, ValueError) and "not found" in str(exc).lower()  # embedded Qdrant


async def _unless_missing[T](call: Awaitable[T]) -> T | None:
    """Run a Qdrant call; None when the collection does not exist (there is nothing to find or delete)."""
    try:
        return await call
    except Exception as exc:
        if _collection_missing(exc):
            return None
        raise


def _is_account(user_id: uuid.UUID) -> models.FieldCondition:
    return models.FieldCondition(key="user_id", match=models.MatchValue(value=str(user_id)))


def create_vector_store(settings: Settings) -> VectorStore:
    """The Qdrant server (full mode; with an API key for a hosted Qdrant), or embedded on disk (lite)."""
    key = settings.qdrant_api_key.get_secret_value() if settings.qdrant_api_key else None
    return VectorStore(settings.effective_qdrant_url, settings.data_dir / "qdrant", api_key=key)
