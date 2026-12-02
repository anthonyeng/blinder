"""Redpanda / Kafka bus (aiokafka). At-least-once: offsets are committed after the handler succeeds.

Locally it talks to Redpanda in plain text. On AWS it talks to Amazon MSK over TLS
(KAFKA_SECURITY_PROTOCOL=SSL; MSK's certificates are publicly trusted, so the default
SSL context is enough) and creates its own topics, replicated on 2 brokers.

Messages carry per-person data (detections, scene text, frame and question ids), so every topic
keeps them only as long as the frames themselves (RETENTION_SECONDS, 10 minutes): `retention.ms`,
plus a short `segment.ms`, because a broker deletes whole closed segments only (the default
segment stays open for days). Set on new topics and again on existing ones at every start.
"""

from __future__ import annotations

import asyncio
import contextlib
import json
from typing import Any, Literal

from aiokafka import AIOKafkaConsumer, AIOKafkaProducer
from aiokafka.admin import AIOKafkaAdminClient, NewTopic
from aiokafka.admin.config_resource import ConfigResource, ConfigResourceType
from aiokafka.errors import TopicAlreadyExistsError
from aiokafka.helpers import create_ssl_context

from blinder.bus import TOPICS, Handler, Message
from blinder.logs import get_logger

log = get_logger(__name__)


SEGMENT_MS_MAX = 60_000  # roll segments every minute, so old ones can go about on time


def topic_retention(retention_ms: int) -> dict[str, str]:
    """Topic settings that delete messages about as soon as the frames they describe."""
    return {"retention.ms": str(retention_ms), "segment.ms": str(min(retention_ms, SEGMENT_MS_MAX))}


def _encode(message: Message) -> bytes:
    return json.dumps(message, separators=(",", ":"), default=str).encode()


class KafkaBus:
    def __init__(
        self,
        bootstrap: str,
        *,
        security_protocol: Literal["PLAINTEXT", "SSL"] = "PLAINTEXT",
        replication_factor: int = 1,
        retention_ms: int | None = None,
    ) -> None:
        self.bootstrap = bootstrap
        self.replication_factor = replication_factor
        self.topic_configs = topic_retention(retention_ms) if retention_ms else None
        self._connection: dict[str, Any] = {
            "bootstrap_servers": bootstrap,
            "security_protocol": security_protocol,
        }
        if security_protocol == "SSL":
            self._connection["ssl_context"] = create_ssl_context()
        self._producer: AIOKafkaProducer | None = None

    async def start(self) -> None:
        await self._ensure_topics()
        self._producer = AIOKafkaProducer(**self._connection, value_serializer=_encode, linger_ms=5)
        await self._producer.start()

    async def _ensure_topics(self) -> None:
        """Create the topics if nobody has (redpanda-init does locally; on MSK auto-create is off),
        and give every topic, new or old, the retention of the frames."""
        admin = AIOKafkaAdminClient(**self._connection)
        try:
            await admin.start()
            existing = set(await admin.list_topics())
            missing = [
                NewTopic(
                    t,
                    num_partitions=3,
                    replication_factor=self.replication_factor,
                    topic_configs=self.topic_configs,
                )
                for t in TOPICS
                if t not in existing
            ]
            if missing:
                with contextlib.suppress(TopicAlreadyExistsError):  # another process was first
                    await admin.create_topics(missing)
            if self.topic_configs:
                await self._set_retention(admin, [t for t in TOPICS if t in existing])
        finally:
            await admin.close()

    async def _set_retention(self, admin: AIOKafkaAdminClient, topics: list[str]) -> None:
        """Topics made before retention was set (or with another RETENTION_SECONDS) get it now.
        A refusal is logged, never fatal: the bus still works, it only keeps messages longer."""
        if not topics or not self.topic_configs:
            return
        try:
            responses = await admin.alter_configs(
                [ConfigResource(ConfigResourceType.TOPIC, t, self.topic_configs) for t in topics]
            )
        except Exception as exc:
            log.warning("bus.topic_retention_failed", topics=topics, error=str(exc)[:200])
            return
        for response in responses:
            for error_code, message, _kind, name in getattr(response, "resources", []):
                if error_code:
                    log.warning("bus.topic_retention_failed", topic=name, code=error_code, error=message)

    async def stop(self) -> None:
        if self._producer:
            await self._producer.stop()
            self._producer = None

    async def publish(self, topic: str, message: Message, key: str | None = None) -> None:
        assert self._producer is not None, "KafkaBus.start() was not called"
        await self._producer.send_and_wait(topic, message, key=key.encode() if key else None)

    async def consume(self, topic: str, group: str, handler: Handler, *, from_beginning: bool = True) -> None:
        consumer = AIOKafkaConsumer(
            topic,
            **self._connection,
            group_id=group,
            enable_auto_commit=False,
            auto_offset_reset="earliest" if from_beginning else "latest",
            value_deserializer=lambda raw: json.loads(raw),
        )
        await consumer.start()
        try:
            async for record in consumer:
                try:
                    await handler(record.value)
                except asyncio.CancelledError:
                    raise
                except Exception:
                    # A broken message must not block the partition forever: log it and move on.
                    log.exception("bus.handler_failed", topic=topic, group=group, offset=record.offset)
                await consumer.commit()
        finally:
            await consumer.stop()

    async def ping(self) -> bool:
        admin = AIOKafkaAdminClient(**self._connection, request_timeout_ms=3000)
        try:
            await admin.start()
            await admin.list_topics()
            return True
        except Exception:
            return False
        finally:
            await admin.close()
