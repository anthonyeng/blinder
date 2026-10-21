"""In-process bus for lite mode and tests: one asyncio.Queue per (topic, group)."""

from __future__ import annotations

import asyncio
from collections import defaultdict

from blinder.bus import Handler, Message
from blinder.logs import get_logger

log = get_logger(__name__)


class MemoryBus:
    def __init__(self) -> None:
        self._queues: dict[str, dict[str, asyncio.Queue[Message]]] = defaultdict(dict)

    async def start(self) -> None:
        return None

    async def stop(self) -> None:
        return None

    def _queue(self, topic: str, group: str) -> asyncio.Queue[Message]:
        groups = self._queues[topic]
        if group not in groups:
            groups[group] = asyncio.Queue(maxsize=1000)
        return groups[group]

    async def publish(self, topic: str, message: Message, key: str | None = None) -> None:
        # Every consumer group gets its own copy; consumers inside a group share one queue.
        for queue in self._queues[topic].values():
            if queue.full():
                queue.get_nowait()  # drop the oldest rather than block the publisher
            queue.put_nowait(dict(message))

    async def consume(self, topic: str, group: str, handler: Handler, *, from_beginning: bool = True) -> None:
        queue = self._queue(topic, group)
        while True:
            message = await queue.get()
            try:
                await handler(message)
            except Exception:
                log.exception("bus.handler_failed", topic=topic, group=group)

    async def ping(self) -> bool:
        return True
