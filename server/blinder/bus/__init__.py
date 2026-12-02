"""Message bus: Redpanda (Kafka API) in full mode, an in-process queue in lite mode.

Both implement the same tiny interface, so workers and the API never know which one runs.
"""

from __future__ import annotations

from collections.abc import Awaitable, Callable
from typing import Any, Protocol

from blinder.config import Settings

FRAMES_KEPT = "frames.kept"
FRAMES_READY = "frames.ready"
FRAMES_DELETED = "frames.deleted"
ALERTS = "alerts"
QA = "qa"
DETECTIONS = "detections"  # the phones' item detections, 1 per phone per second (for Claude's context)
SCENE = "scene"  # Claude's "what's around" for a watched account
DANGER = "danger"  # a danger alert was created, acknowledged or cancelled (for the dashboards)
TOPICS = (FRAMES_KEPT, FRAMES_READY, FRAMES_DELETED, ALERTS, QA, DETECTIONS, SCENE, DANGER)

Message = dict[str, Any]
Handler = Callable[[Message], Awaitable[None]]


class Bus(Protocol):
    async def start(self) -> None: ...
    async def stop(self) -> None: ...
    async def publish(self, topic: str, message: Message, key: str | None = None) -> None: ...

    async def consume(self, topic: str, group: str, handler: Handler, *, from_beginning: bool = True) -> None:
        """Run forever: call `handler` for each message; consumers sharing `group` split the work."""
        ...

    async def ping(self) -> bool: ...


def create_bus(settings: Settings) -> Bus:
    if settings.is_lite:
        from blinder.bus.memory import MemoryBus

        return MemoryBus()
    from blinder.bus.kafka import KafkaBus

    return KafkaBus(
        settings.kafka_bootstrap,
        security_protocol=settings.kafka_security_protocol,
        replication_factor=settings.kafka_replication_factor,
        retention_ms=settings.retention_seconds * 1000,  # messages name people's frames: same 10 minutes
    )
