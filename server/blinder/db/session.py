"""Async database engine and sessions (asyncpg)."""

from __future__ import annotations

from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from datetime import UTC, datetime
from typing import Any

from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker, create_async_engine

from blinder.db.models import Heartbeat


class Database:
    def __init__(self, url: str, *, pool_size: int = 10) -> None:
        self.engine: AsyncEngine = create_async_engine(
            url, pool_size=pool_size, max_overflow=10, pool_pre_ping=True, pool_recycle=1800
        )
        self.sessions = async_sessionmaker(self.engine, expire_on_commit=False)

    @asynccontextmanager
    async def session(self) -> AsyncIterator[AsyncSession]:
        """A session inside a transaction: committed on success, rolled back on error."""
        async with self.sessions() as session, session.begin():
            yield session

    async def ping(self) -> bool:
        try:
            async with self.engine.connect() as conn:
                await conn.exec_driver_sql("SELECT 1")
            return True
        except Exception:
            return False

    async def heartbeat(self, name: str, info: dict[str, Any] | None = None) -> None:
        stmt = insert(Heartbeat).values(name=name, last_seen_at=datetime.now(UTC), info=info or {})
        stmt = stmt.on_conflict_do_update(
            index_elements=[Heartbeat.name],
            set_={"last_seen_at": stmt.excluded.last_seen_at, "info": stmt.excluded.info},
        )
        async with self.session() as s:
            await s.execute(stmt)

    async def close(self) -> None:
        await self.engine.dispose()
