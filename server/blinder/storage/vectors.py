"""Qdrant vector search ("search by meaning").

Collection "frames": one point per kept frame. Point id = frame id, vector = SigLIP 2
image embedding (cosine), payload = {frame_id, user_id, captured_at (epoch seconds), session_id}.
Every search is filtered to one account (user_id) and a time window.
Full mode talks to the Qdrant server; lite mode uses Qdrant's embedded on-disk mode.
"""

from __future__ import annotations

import uuid
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

from qdrant_client import AsyncQdrantClient, models

from blinder.config import Settings

COLLECTION = "frames"


@dataclass(frozen=True)
class VectorHit:
    frame_id: uuid.UUID
    cosine: float


class VectorStore:
    def __init__(self, url: str | None, local_path: Path | None = None, api_key: str | None = None) -> None:
        self.embedded = not url
        self._collection_known = False
        if url:
            self.client = AsyncQdrantClient(url=url, api_key=api_key, timeout=10)
        else:
            assert local_path is not None, "lite mode needs a local path for embedded Qdrant"
            local_path.mkdir(parents=True, exist_ok=True)
            self.client = AsyncQdrantClient(path=str(local_path))

    async def ensure_collection(self, dim: int) -> None:
        self._collection_known = True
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
        await self.client.upsert(
            COLLECTION,
            points=[
                models.PointStruct(
                    id=str(frame_id),
                    vector=vector,
                    payload={
                        "frame_id": str(frame_id),
                        "user_id": str(user_id) if user_id else None,
                        "captured_at": captured_at.timestamp(),
                        "session_id": session_id,
                    },
                )
            ],
        )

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
        result = await self.client.query_points(
            COLLECTION,
            query=vector,
            query_filter=only_this_account_and_window,
            limit=limit,
            with_payload=False,
        )
        return [VectorHit(uuid.UUID(str(p.id)), float(p.score)) for p in result.points]

    async def _has_collection(self) -> bool:
        """Deleting from a collection that was never created (nothing embedded yet) is a no-op."""
        if not self._collection_known:
            self._collection_known = await self.client.collection_exists(COLLECTION)
        return self._collection_known

    async def delete(self, frame_ids: list[uuid.UUID]) -> None:
        if frame_ids and await self._has_collection():
            await self.client.delete(
                COLLECTION, points_selector=models.PointIdsList(points=[str(i) for i in frame_ids])
            )

    async def delete_older_than(self, cutoff: datetime) -> None:
        """Also removes orphan points whose database row is already gone."""
        if not await self._has_collection():
            return
        await self.client.delete(
            COLLECTION,
            points_selector=models.FilterSelector(
                filter=models.Filter(
                    must=[models.FieldCondition(key="captured_at", range=models.Range(lt=cutoff.timestamp()))]
                )
            ),
        )

    async def delete_for_user(self, user_id: uuid.UUID) -> None:
        """Every vector of one account (account deletion)."""
        if await self._has_collection():
            await self.client.delete(
                COLLECTION,
                points_selector=models.FilterSelector(filter=models.Filter(must=[_is_account(user_id)])),
            )

    async def count(self) -> int:
        if not await self._has_collection():
            return 0
        result = await self.client.count(COLLECTION, exact=True)
        return int(result.count)

    async def ping(self) -> bool:
        try:
            await self.client.get_collections()
            return True
        except Exception:
            return False

    async def close(self) -> None:
        await self.client.close()


def _is_account(user_id: uuid.UUID) -> models.FieldCondition:
    return models.FieldCondition(key="user_id", match=models.MatchValue(value=str(user_id)))


def create_vector_store(settings: Settings) -> VectorStore:
    """The Qdrant server (full mode; with an API key for a hosted Qdrant), or embedded on disk (lite)."""
    key = settings.qdrant_api_key.get_secret_value() if settings.qdrant_api_key else None
    return VectorStore(settings.effective_qdrant_url, settings.data_dir / "qdrant", api_key=key)
