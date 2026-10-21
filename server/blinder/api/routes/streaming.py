"""Client configuration and LiveKit tokens (the server mints them; the phone holds no key)."""

from __future__ import annotations

import secrets
from datetime import timedelta
from typing import Any

from fastapi import APIRouter

from blinder.api.deps import AnyAuth, ServicesDep
from blinder.config import LANGUAGES

router = APIRouter(prefix="/api")


@router.get("/config")
async def config(_: AnyAuth, services: ServicesDep) -> dict[str, Any]:
    s = services.settings
    return {
        "mode": s.mode,
        "stream": "http" if s.is_lite else "livekit",
        "livekit_url": s.livekit_url_for_clients,
        "room": s.livekit_room,
        "languages": list(LANGUAGES),
        "retention_seconds": s.retention_seconds,
        "max_kept_fps": s.max_kept_fps,
        "tts": "elevenlabs" if services.pipeline.tts_on else "device",
        "door_alerts": True,
        "confidence_threshold": s.confidence_threshold,
    }


@router.post("/livekit/token")
async def livekit_token(who: AnyAuth, services: ServicesDep) -> dict[str, str]:
    from livekit import api

    s = services.settings
    if who.kind == "device":
        identity = f"phone-{who.device_id}"
        grants = api.VideoGrants(
            room_join=True, room=s.livekit_room, can_publish=True, can_publish_data=True, can_subscribe=False
        )
    else:
        identity = f"dashboard-{secrets.token_hex(4)}"
        grants = api.VideoGrants(
            room_join=True, room=s.livekit_room, can_publish=False, can_publish_data=False, can_subscribe=True
        )
    token = (
        api.AccessToken(s.livekit_api_key, s.livekit_api_secret.get_secret_value())
        .with_identity(identity)
        .with_name(identity)
        .with_grants(grants)
        .with_ttl(timedelta(hours=6))
        .to_jwt()
    )
    return {"url": s.livekit_url_for_clients, "token": token, "room": s.livekit_room, "identity": identity}
