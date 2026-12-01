"""Image files: MinIO (S3 API) in full mode, a local folder in lite mode and tests.

The same S3 client talks to MinIO locally and to Amazon S3 on AWS. On AWS it has no keys
at all: S3_CREDENTIALS=iam makes it use the container's IAM role (ECS task role).
The MinIO Python client is synchronous, so every call runs in a worker thread.
"""

from __future__ import annotations

import asyncio
import io
import shutil
from datetime import datetime
from pathlib import Path
from typing import Protocol
from urllib.parse import urlparse

from blinder.config import Settings

# Danger-alert snapshots (`danger/<person>/<alert>.jpg`) are kept for days, not minutes: the
# frames' age sweep (`delete_older_than`) never touches them. The cleanup job removes them by row.
DANGER_PREFIX = "danger/"


def danger_snapshot_key(person_id: object, alert_id: object) -> str:
    return f"{DANGER_PREFIX}{person_id}/{alert_id}.jpg"


class ImageStore(Protocol):
    async def ensure_ready(self) -> None: ...
    async def put(self, key: str, data: bytes, content_type: str = "image/jpeg") -> None: ...
    async def get(self, key: str) -> bytes | None: ...
    async def delete_many(self, keys: list[str]) -> int: ...
    async def delete_prefix(self, prefix: str) -> int: ...
    async def delete_older_than(self, cutoff: datetime) -> int: ...
    async def ping(self) -> bool: ...


class MinioImageStore:
    def __init__(
        self,
        endpoint: str,
        access_key: str | None,
        secret_key: str | None,
        bucket: str,
        *,
        region: str | None = None,
        use_iam_role: bool = False,
    ) -> None:
        from minio import Minio
        from minio.credentials import IamAwsProvider

        url = urlparse(endpoint)
        self.bucket = bucket
        self.client = Minio(
            url.netloc or url.path,
            access_key=None if use_iam_role else access_key,
            secret_key=None if use_iam_role else secret_key,
            credentials=IamAwsProvider() if use_iam_role else None,
            secure=url.scheme == "https",
            region=region,
        )

    async def ensure_ready(self) -> None:
        def _ensure() -> None:
            if not self.client.bucket_exists(self.bucket):
                self.client.make_bucket(self.bucket)

        await asyncio.to_thread(_ensure)

    async def put(self, key: str, data: bytes, content_type: str = "image/jpeg") -> None:
        await asyncio.to_thread(
            self.client.put_object, self.bucket, key, io.BytesIO(data), len(data), content_type=content_type
        )

    async def get(self, key: str) -> bytes | None:
        from minio.error import S3Error

        def _get() -> bytes | None:
            try:
                response = self.client.get_object(self.bucket, key)
            except S3Error as exc:
                if exc.code in ("NoSuchKey", "NoSuchObject"):
                    return None
                raise
            try:
                return response.read()
            finally:
                response.close()
                response.release_conn()

        return await asyncio.to_thread(_get)

    async def delete_many(self, keys: list[str]) -> int:
        from minio.deleteobjects import DeleteObject

        if not keys:
            return 0

        def _delete() -> int:
            errors = list(self.client.remove_objects(self.bucket, [DeleteObject(k) for k in keys]))
            return len(keys) - len(errors)

        return await asyncio.to_thread(_delete)

    async def delete_prefix(self, prefix: str) -> int:
        """Every image under a prefix, e.g. all images of one account (account deletion)."""

        def _keys() -> list[str]:
            return [
                obj.object_name
                for obj in self.client.list_objects(self.bucket, prefix=prefix, recursive=True)
                if obj.object_name
            ]

        return await self.delete_many(await asyncio.to_thread(_keys))

    async def delete_older_than(self, cutoff: datetime) -> int:
        """Safety sweep: remove images whose database row never got written (e.g. a crash mid-ingest).
        Danger-alert snapshots are not frames and are left alone."""

        def _old_keys() -> list[str]:
            return [
                obj.object_name
                for obj in self.client.list_objects(self.bucket, recursive=True)
                if obj.object_name
                and not obj.object_name.startswith(DANGER_PREFIX)
                and obj.last_modified
                and obj.last_modified < cutoff
            ]

        keys = await asyncio.to_thread(_old_keys)
        return await self.delete_many(keys)

    async def ping(self) -> bool:
        try:
            return await asyncio.to_thread(self.client.bucket_exists, self.bucket)
        except Exception:
            return False


class LocalImageStore:
    """Images as files under <data_dir>/images. Used by lite mode and tests."""

    def __init__(self, root: Path) -> None:
        self.root = root

    def _path(self, key: str) -> Path:
        path = (self.root / key).resolve()
        if not path.is_relative_to(self.root.resolve()):
            raise ValueError(f"bad image key: {key!r}")
        return path

    async def ensure_ready(self) -> None:
        self.root.mkdir(parents=True, exist_ok=True)

    async def put(self, key: str, data: bytes, content_type: str = "image/jpeg") -> None:
        path = self._path(key)
        path.parent.mkdir(parents=True, exist_ok=True)
        await asyncio.to_thread(path.write_bytes, data)

    async def get(self, key: str) -> bytes | None:
        path = self._path(key)
        if not path.exists():
            return None
        return await asyncio.to_thread(path.read_bytes)

    async def delete_many(self, keys: list[str]) -> int:
        deleted = 0
        for key in keys:
            path = self._path(key)
            if path.exists():
                path.unlink()
                deleted += 1
        return deleted

    async def delete_prefix(self, prefix: str) -> int:
        folder = self._path(prefix)
        if not folder.is_dir():
            return 0
        files = [p for p in folder.rglob("*") if p.is_file()]
        await asyncio.to_thread(shutil.rmtree, folder)
        return len(files)

    async def delete_older_than(self, cutoff: datetime) -> int:
        deleted = 0
        limit = cutoff.timestamp()
        keep = (self.root / DANGER_PREFIX).resolve()
        for path in self.root.rglob("*.jpg"):
            if path.resolve().is_relative_to(keep):
                continue  # danger-alert snapshots are not frames
            if path.stat().st_mtime < limit:
                path.unlink()
                deleted += 1
        return deleted

    async def ping(self) -> bool:
        return self.root.exists()


def create_image_store(settings: Settings) -> ImageStore:
    if settings.effective_storage_backend == "local":
        return LocalImageStore(settings.data_dir / "images")
    return MinioImageStore(
        settings.s3_endpoint,
        settings.s3_access_key,
        settings.s3_secret_key.get_secret_value(),
        settings.s3_bucket,
        region=settings.s3_region,
        use_iam_role=settings.s3_credentials == "iam",
    )
