"""Door alerts, live status, the dashboard WebSocket, and participant feedback."""

from __future__ import annotations

import asyncio
import uuid
from datetime import UTC, datetime
from typing import Any

from fastapi import APIRouter, Query, Request, WebSocket, WebSocketDisconnect, status
from sqlalchemy import func, select

from blinder.api.deps import Admin, DeviceAuth, ServicesDep, client_ip, rate_limit
from blinder.api.schemas import AlertBody, FeedbackBody
from blinder.api.security import SESSION_COOKIE, verify_session
from blinder.api.serialize import alert_json, iso
from blinder.api.status import build_status
from blinder.bus import ALERTS
from blinder.db.models import Alert, Feedback

router = APIRouter(prefix="/api")


@router.post("/alerts", status_code=status.HTTP_202_ACCEPTED)
async def post_alert(body: AlertBody, who: DeviceAuth, services: ServicesDep) -> dict[str, str]:
    rate_limit(services, "alerts", str(who.device_id), per_minute=30)
    at = datetime.now(UTC)
    alert = Alert(
        id=uuid.uuid4(),
        at=at,
        kind=body.kind,
        confidence=body.confidence,
        box=body.box,
        device_id=who.device_id,
        user_id=who.user_id,
    )
    async with services.db.session() as s:
        s.add(alert)
    await services.bus.publish(
        ALERTS,
        {
            "id": str(alert.id),
            "user_id": str(who.user_id),
            "kind": alert.kind,
            "confidence": alert.confidence,
            "box": alert.box,
            "at": iso(at),
            "device_id": str(who.device_id),
        },
    )
    return {"id": str(alert.id)}


@router.get("/alerts")
async def list_alerts(
    _: Admin,
    services: ServicesDep,
    limit: int = Query(50, ge=1, le=200),
    user_id: uuid.UUID | None = None,
) -> dict[str, Any]:
    stmt = select(Alert).order_by(Alert.at.desc()).limit(limit)
    if user_id is not None:
        stmt = stmt.where(Alert.user_id == user_id)
    async with services.db.session() as s:
        alerts = (await s.execute(stmt)).scalars().all()
    return {"items": [alert_json(a) for a in alerts]}


@router.get("/vocabulary")
async def vocabulary(who: DeviceAuth, services: ServicesDep) -> dict[str, Any]:
    """The items this phone should score now: Claude's latest focus for its account, else the default."""
    assert who.user_id is not None
    focus, updated_at = services.scene.focus_for(who.user_id)
    return {"focus": focus, "updated_at": updated_at}


@router.get("/status")
async def status_snapshot(_: Admin, services: ServicesDep) -> dict[str, Any]:
    return await build_status(services)


@router.websocket("/ws")
async def websocket(ws: WebSocket) -> None:
    services = ws.app.state.services
    await ws.accept()
    if not verify_session(
        ws.cookies.get(SESSION_COOKIE), services.settings.session_secret.get_secret_value()
    ):
        # Accept first, then close with 4401 so the browser sees the code (a refused handshake is only "1006")
        await ws.close(code=4401, reason="login required")
        return
    hub = ws.app.state.hub
    queue = hub.subscribe()

    async def receive() -> None:
        while True:
            message = await ws.receive_json()
            if not isinstance(message, dict):
                continue
            if message.get("type") == "ping":
                await ws.send_json({"type": "pong"})
            elif message.get("type") == "watch":
                # Which account this dashboard shows: Claude's scene check runs only for watched accounts.
                try:
                    watched = uuid.UUID(str(message["user_id"])) if message.get("user_id") else None
                except ValueError:
                    watched = None
                hub.watch(queue, watched)

    receiver = asyncio.create_task(receive())
    try:
        await ws.send_json(
            {
                "type": "hello",
                "mode": services.settings.mode,
                "retention_seconds": services.settings.retention_seconds,
            }
        )
        await ws.send_json({"type": "status", **(await build_status(services))})
        while True:
            getter = asyncio.create_task(queue.get())
            done, _ = await asyncio.wait({getter, receiver}, return_when=asyncio.FIRST_COMPLETED)
            if receiver in done:
                getter.cancel()
                break
            await ws.send_json(getter.result())
    except (WebSocketDisconnect, RuntimeError):
        pass
    finally:
        receiver.cancel()
        hub.unsubscribe(queue)


@router.post("/feedback", status_code=status.HTTP_201_CREATED)
async def post_feedback(body: FeedbackBody, request: Request, services: ServicesDep) -> dict[str, str]:
    rate_limit(services, "feedback", client_ip(request), per_minute=10 / 60, burst=10)
    row = Feedback(
        id=uuid.uuid4(),
        consent=True,
        language=body.language,
        alias=body.alias or None,
        ratings=body.ratings.model_dump(),
        would_use_again=body.would_use_again,
        comments=body.comments,
    )
    async with services.db.session() as s:
        s.add(row)
    return {"id": str(row.id)}


@router.get("/feedback")
async def list_feedback(_: Admin, services: ServicesDep) -> dict[str, Any]:
    async with services.db.session() as s:
        rows = (await s.execute(select(Feedback).order_by(Feedback.submitted_at.desc()))).scalars().all()
        count = (await s.execute(select(func.count()).select_from(Feedback))).scalar_one()
    keys = ("usefulness", "speed", "clarity", "trust")
    avg = {k: round(sum(r.ratings[k] for r in rows) / len(rows), 2) if rows else None for k in keys}
    return {
        "items": [
            {
                "id": str(r.id),
                "submitted_at": iso(r.submitted_at),
                "language": r.language,
                "alias": r.alias,
                "ratings": r.ratings,
                "would_use_again": r.would_use_again,
                "comments": r.comments,
            }
            for r in rows
        ],
        "summary": {
            "count": count,
            "avg": avg,
            "would_use_again": sum(1 for r in rows if r.would_use_again),
        },
    }
