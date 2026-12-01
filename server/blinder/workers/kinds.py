"""The three workers. Each loads its model once, then processes frames in a thread."""

from __future__ import annotations

import asyncio
import uuid
from datetime import datetime
from typing import Any

from blinder.bus import Bus, Message
from blinder.config import Settings
from blinder.db.session import Database
from blinder.storage.images import ImageStore
from blinder.storage.vectors import VectorStore
from blinder.vision.quality import Image
from blinder.workers.base import FrameWorker


class OcrWorker(FrameWorker):
    """PaddleOCR (EN/FR/AR) -> frames.ocr_text, ocr_confidence, ocr_lines."""

    kind = "ocr"

    def __init__(self, settings: Settings, db: Database, images: ImageStore, bus: Bus) -> None:
        super().__init__(db, images, bus)
        self.settings = settings
        self.engine: Any = None

    async def setup(self) -> None:
        from blinder.vision.ocr import OcrEngine

        self.engine = await asyncio.to_thread(OcrEngine, self.settings.ocr_min_confidence)

    async def process(self, image: Image, message: Message) -> dict[str, Any]:
        result = await asyncio.to_thread(self.engine.read, image)
        return {"ocr_text": result.text, "ocr_confidence": result.confidence, "ocr_lines": result.as_json()}


class ObjectWorker(FrameWorker):
    """YOLO (COCO + fine-tuned door model + Open Images Everyday; TensorRT on NVIDIA) -> frames.objects."""

    kind = "objects"

    def __init__(self, settings: Settings, db: Database, images: ImageStore, bus: Bus) -> None:
        super().__init__(db, images, bus)
        self.settings = settings
        self.detector: Any = None

    async def setup(self) -> None:
        from blinder.vision.yolo import ObjectDetector, ensure_weights

        s = self.settings
        weights = await asyncio.to_thread(ensure_weights, s.yolo_model, s.models_dir / "yolo")
        self.detector = await asyncio.to_thread(
            ObjectDetector,
            weights,
            s.door_model,
            s.yolo_device,
            s.yolo_tensorrt,
            s.object_min_confidence,
            s.everyday_model,
        )

    async def process(self, image: Image, message: Message) -> dict[str, Any]:
        return {"objects": await asyncio.to_thread(self.detector.detect, image)}


class EmbedWorker(FrameWorker):
    """SigLIP 2 image embedding -> Qdrant point (same id as the frame)."""

    kind = "embed"

    def __init__(
        self,
        settings: Settings,
        db: Database,
        images: ImageStore,
        bus: Bus,
        vectors: VectorStore,
        embedder: Any = None,
    ) -> None:
        super().__init__(db, images, bus)
        self.settings = settings
        self.vectors = vectors
        self.embedder = embedder

    async def setup(self) -> None:
        if self.embedder is None:
            from blinder.vision.siglip import SiglipEmbedder

            self.embedder = await asyncio.to_thread(
                SiglipEmbedder,
                self.settings.siglip_model,
                self.settings.yolo_device,
                self.settings.models_dir / "hf",
            )
        await self.vectors.ensure_collection(self.embedder.dim)

    async def process(self, image: Image, message: Message) -> dict[str, Any]:
        rgb = image[:, :, ::-1].copy()
        vector = await asyncio.to_thread(self.embedder.embed_image, rgb)
        await self.vectors.upsert(
            uuid.UUID(message["frame_id"]),
            vector,
            datetime.fromisoformat(message["captured_at"]),
            message.get("session_id", ""),
            uuid.UUID(message["user_id"]) if message.get("user_id") else None,
        )
        return {}

    async def after_commit(self, frame_id: uuid.UUID, exists: bool) -> None:
        if not exists:
            await self.vectors.delete([frame_id])  # the frame was deleted while we embedded it
