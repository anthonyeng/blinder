"""Live updates for the dashboard over WebSocket.

The API process listens to the Kafka topics with its own consumer group (starting at
"latest"), turns each message into the event shape of docs/API.md, and broadcasts it
to every connected browser. A status snapshot goes out every 2 seconds.
"""

from __future__ import annotations

import asyncio
import contextlib
import uuid
from typing import Any

from sqlalchemy import select

from blinder.api.serialize import frame_json, iso, question_json
from blinder.api.services import Services
from blinder.api.status import build_status
from blinder.bus import (
    ALERTS,
    DANGER,
    DETECTIONS,
    FRAMES_DELETED,
    FRAMES_KEPT,
    FRAMES_READY,
    QA,
    SCENE,
    Message,
)
from blinder.db.models import Frame, Question
from blinder.logs import get_logger
from blinder.metrics import WS_CLIENTS

log = get_logger(__name__)

Event = dict[str, Any]


class EventHub:
    def __init__(self) -> None:
        self._clients: set[asyncio.Queue[Event]] = set()
        self._watching: dict[asyncio.Queue[Event], uuid.UUID] = {}  # client -> account it shows

    def subscribe(self) -> asyncio.Queue[Event]:
        queue: asyncio.Queue[Event] = asyncio.Queue(maxsize=200)
        self._clients.add(queue)
        WS_CLIENTS.set(len(self._clients))
        return queue

    def unsubscribe(self, queue: asyncio.Queue[Event]) -> None:
        self._clients.discard(queue)
        self._watching.pop(queue, None)
        WS_CLIENTS.set(len(self._clients))

    def watch(self, queue: asyncio.Queue[Event], user_id: uuid.UUID | None) -> None:
        """The dashboard behind `queue` now shows this account (None: no single account)."""
        if user_id is None:
            self._watching.pop(queue, None)
        else:
            self._watching[queue] = user_id

    def watched_accounts(self) -> set[uuid.UUID]:
        """Accounts some dashboard is looking at right now: only these get Claude's scene check."""
        return set(self._watching.values())

    @property
    def has_clients(self) -> bool:
        return bool(self._clients)

    def broadcast(self, event: Event) -> None:
        for queue in list(self._clients):
            if queue.full():
                with contextlib.suppress(asyncio.QueueEmpty):
                    queue.get_nowait()  # a slow browser loses old events, never blocks the server
            queue.put_nowait(event)


async def frame_event(services: Services, frame_id: str, event_type: str) -> Event | None:
    async with services.db.session() as s:
        frame = (await s.execute(select(Frame).where(Frame.id == uuid.UUID(frame_id)))).scalar_one_or_none()
    if frame is None:
        return None
    if event_type == "frame.kept":
        return {
            "type": "frame.kept",
            "frame": {
                "id": frame_id,
                "user_id": str(frame.user_id) if frame.user_id else None,
                "captured_at": iso(frame.captured_at),
                "image_url": f"/api/frames/{frame_id}/image",
            },
        }
    return {"type": "frame.ready", "frame": frame_json(frame, services.settings.retention_seconds)}


async def question_event(services: Services, question_id: str) -> Event | None:
    async with services.db.session() as s:
        q = (
            await s.execute(select(Question).where(Question.id == uuid.UUID(question_id)))
        ).scalar_one_or_none()
        if q is None:
            return None
        rows = (
            (await s.execute(select(Frame.id, Frame.captured_at).where(Frame.id.in_(q.frame_ids)))).all()
            if q.frame_ids
            else []
        )
        existing = {frame_id: captured_at for frame_id, captured_at in rows}
    return {"type": "question", "question": question_json(q, existing)}


def start_bridges(services: Services, hub: EventHub) -> list[asyncio.Task[None]]:
    group = f"api-{uuid.uuid4().hex[:8]}"  # every API process gets every event

    async def on_kept(msg: Message) -> None:
        if hub.has_clients and (event := await frame_event(services, msg["frame_id"], "frame.kept")):
            hub.broadcast(event)

    async def on_ready(msg: Message) -> None:
        if hub.has_clients and (event := await frame_event(services, msg["frame_id"], "frame.ready")):
            hub.broadcast(event)

    async def on_deleted(msg: Message) -> None:
        hub.broadcast({"type": "frames.deleted", "ids": msg.get("ids", []), "count": len(msg.get("ids", []))})

    async def on_alert(msg: Message) -> None:
        hub.broadcast(
            {
                "type": "alert",
                "alert": {k: msg.get(k) for k in ("id", "user_id", "kind", "confidence", "box", "at")},
            }
        )

    async def on_danger(msg: Message) -> None:
        # A danger alert was created, acknowledged or cancelled: the dashboard re-reads its list.
        keys = ("event", "id", "person_user_id", "kind", "status", "at")
        hub.broadcast({"type": "danger_alert", "alert": {k: msg.get(k) for k in keys}})

    async def on_qa(msg: Message) -> None:
        if hub.has_clients and (event := await question_event(services, msg["question_id"])):
            hub.broadcast(event)

    async def on_detections(msg: Message) -> None:
        services.scene.on_detections(msg)

    async def on_scene(msg: Message) -> None:
        services.scene.on_scene(msg)  # every API process learns the focus, whichever ran Claude
        hub.broadcast({"type": "scene", "scene": msg})

    async def status_loop() -> None:
        while True:
            await asyncio.sleep(2)
            if not hub.has_clients:
                continue
            try:
                hub.broadcast({"type": "status", **(await build_status(services))})
            except Exception:
                log.exception("events.status_failed")

    bus = services.bus
    return [
        asyncio.create_task(bus.consume(FRAMES_KEPT, group, on_kept, from_beginning=False)),
        asyncio.create_task(bus.consume(FRAMES_READY, group, on_ready, from_beginning=False)),
        asyncio.create_task(bus.consume(FRAMES_DELETED, group, on_deleted, from_beginning=False)),
        asyncio.create_task(bus.consume(ALERTS, group, on_alert, from_beginning=False)),
        asyncio.create_task(bus.consume(DANGER, group, on_danger, from_beginning=False)),
        asyncio.create_task(bus.consume(QA, group, on_qa, from_beginning=False)),
        asyncio.create_task(bus.consume(DETECTIONS, group, on_detections, from_beginning=False)),
        asyncio.create_task(bus.consume(SCENE, group, on_scene, from_beginning=False)),
        asyncio.create_task(services.scene.loop(hub.watched_accounts)),
        asyncio.create_task(status_loop()),
    ]
