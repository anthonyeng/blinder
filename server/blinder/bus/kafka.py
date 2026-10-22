"""Redpanda / Kafka bus (aiokafka). At-least-once: offsets are committed after the handler succeeds.

Locally it talks to Redpanda in plain text. On AWS it talks to Amazon MSK over TLS
(KAFKA_SECURITY_PROTOCOL=SSL; MSK's certificates are publicly trusted, so the default
SSL context is enough) and creates its own topics, replicated on 2 brokers.
"""

from __future__ import annotations

import asyncio
import json
from typing import Any, Literal

from aiokafka import AIOKafkaConsumer, AIOKafkaProducer
from aiokafka.admin import AIOKafkaAdminClient, NewTopic
from aiokafka.errors import TopicAlreadyExistsError
from aiokafka.helpers import create_ssl_context

from blinder.bus import TOPICS, Handler, Message
from blinder.logs import get_logger

log = get_logger(__name__)


def _encode(message: Message) -> bytes:
    return json.dumps(message, separators=(",", ":"), default=str).encode()


class KafkaBus:
    def __init__(
        self,
        bootstrap: str,
        *,
        security_protocol: Literal["PLAINTEXT", "SSL"] = "PLAINTEXT",
        replication_factor: int = 1,
    ) -> None:
        self.bootstrap = bootstrap
        self.replication_factor = replication_factor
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
        """Create the topics if nobody has (redpanda-init does locally; on MSK auto-create is off)."""
        admin = AIOKafkaAdminClient(**self._connection)
        try:
            await admin.start()
            existing = set(await admin.list_topics())
            missing = [
                NewTopic(t, num_partitions=3, replication_factor=self.replication_factor)
                for t in TOPICS
                if t not in existing
            ]
            if missing:
                await admin.create_topics(missing)
        except TopicAlreadyExistsError:
            pass
        finally:
            await admin.close()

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
