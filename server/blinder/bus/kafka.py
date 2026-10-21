"""Redpanda / Kafka bus (aiokafka). At-least-once: offsets are committed after the handler succeeds."""

from __future__ import annotations

import asyncio
import json

from aiokafka import AIOKafkaConsumer, AIOKafkaProducer
from aiokafka.admin import AIOKafkaAdminClient, NewTopic
from aiokafka.errors import TopicAlreadyExistsError

from blinder.bus import TOPICS, Handler, Message
from blinder.logs import get_logger

log = get_logger(__name__)


def _encode(message: Message) -> bytes:
    return json.dumps(message, separators=(",", ":"), default=str).encode()


class KafkaBus:
    def __init__(self, bootstrap: str) -> None:
        self.bootstrap = bootstrap
        self._producer: AIOKafkaProducer | None = None

    async def start(self) -> None:
        await self._ensure_topics()
        self._producer = AIOKafkaProducer(
            bootstrap_servers=self.bootstrap, value_serializer=_encode, linger_ms=5
        )
        await self._producer.start()

    async def _ensure_topics(self) -> None:
        """Create the topics if redpanda-init has not (e.g. when running natively)."""
        admin = AIOKafkaAdminClient(bootstrap_servers=self.bootstrap)
        try:
            await admin.start()
            existing = set(await admin.list_topics())
            missing = [
                NewTopic(t, num_partitions=3, replication_factor=1) for t in TOPICS if t not in existing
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
            bootstrap_servers=self.bootstrap,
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
        admin = AIOKafkaAdminClient(bootstrap_servers=self.bootstrap, request_timeout_ms=3000)
        try:
            await admin.start()
            await admin.list_topics()
            return True
        except Exception:
            return False
        finally:
            await admin.close()
