"""The live status shown on the dashboard (GET /api/status and the WebSocket "status" event)."""

from __future__ import annotations

from datetime import UTC, datetime, timedelta
from typing import Any

from sqlalchemy import func, select

from blinder.api.serialize import iso
from blinder.api.services import Services
from blinder.db.models import Frame, Heartbeat

STALE = timedelta(seconds=20)


async def build_status(services: Services) -> dict[str, Any]:
    now = datetime.now(UTC)
    minute_ago = now - timedelta(seconds=60)
    async with services.db.session() as s:
        total, oldest, newest, last_minute, ocr_lag, obj_lag, emb_lag = (
            await s.execute(
                select(
                    func.count(),
                    func.min(Frame.captured_at),
                    func.max(Frame.captured_at),
                    func.count().filter(Frame.captured_at > minute_ago),
                    func.count().filter(Frame.ocr_done.is_(False)),
                    func.count().filter(Frame.objects_done.is_(False)),
                    func.count().filter(Frame.embed_done.is_(False)),
                )
            )
        ).one()
        beats = {b.name: b for b in (await s.execute(select(Heartbeat))).scalars()}

    def fresh(name: str) -> bool:
        beat = beats.get(name)
        return beat is not None and now - beat.last_seen_at < STALE

    if services.settings.is_lite:
        # lite mode: the phone uploads frames over HTTP to this very process
        ingest_info: dict[str, Any] = {
            "phone_connected": services.ingest.last_frame_at is not None
            and now - services.ingest.last_frame_at < timedelta(seconds=5),
            "last_frame_at": iso(services.ingest.last_frame_at),
            **services.ingest.rates(),
        }
        ingest_fresh = True
    else:
        ingest_info = beats["ingest"].info if "ingest" in beats else {}
        ingest_fresh = fresh("ingest")

    cleanup = beats.get("cleanup")
    return {
        "mode": services.settings.mode,
        "phone": {
            "connected": bool(ingest_info.get("phone_connected")) and ingest_fresh,
            "identity": ingest_info.get("identity"),
            "last_frame_at": ingest_info.get("last_frame_at"),
            "stats": ingest_info.get("stats"),
        },
        "pipeline": {
            "received_fps": ingest_info.get("received_fps", 0.0),
            "kept_fps": ingest_info.get("kept_fps", 0.0),
            "kept_last_minute": last_minute,
            "lag": {"ocr": ocr_lag, "objects": obj_lag, "embed": emb_lag},
        },
        "storage": {"frames": total, "oldest_at": iso(oldest), "newest_at": iso(newest)},
        "retention_seconds": services.settings.retention_seconds,
        "last_cleanup": {"at": cleanup.info.get("at"), "deleted": cleanup.info.get("deleted", 0)}
        if cleanup
        else None,
        "workers": {
            name: iso(beats[name].last_seen_at) if name in beats else None
            for name in ("ingest", "worker-ocr", "worker-objects", "worker-embed", "cleanup")
        },
    }
