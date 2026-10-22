"""Remove phones from the LiveKit room when their account signs out, is disabled or is deleted.

Their LiveKit token would otherwise keep working until it expires (6 h). Best effort: a phone
that is not in the room right now is simply skipped. The ingest process also stops reading a
phone's video as soon as its token is no longer valid (see LiveKitSource).
"""

from __future__ import annotations

import uuid

from blinder.config import Settings
from blinder.logs import get_logger

log = get_logger(__name__)


def _http_url(ws_url: str) -> str:
    return ws_url.replace("wss://", "https://", 1).replace("ws://", "http://", 1)


async def remove_phones(settings: Settings, device_ids: list[uuid.UUID]) -> None:
    if settings.is_lite or not device_ids:
        return  # lite mode has no LiveKit: the phone uploads frames over HTTP with its token
    from livekit import api

    lk = api.LiveKitAPI(
        _http_url(settings.livekit_url),
        settings.livekit_api_key,
        settings.livekit_api_secret.get_secret_value(),
    )
    try:
        for device_id in device_ids:
            try:
                await lk.room.remove_participant(
                    api.RoomParticipantIdentity(room=settings.livekit_room, identity=f"phone-{device_id}")
                )
                log.info("livekit.phone_removed", device_id=str(device_id))
            except Exception as exc:  # not in the room right now (the usual case), or LiveKit is down
                log.debug("livekit.phone_not_removed", device_id=str(device_id), reason=str(exc)[:120])
    finally:
        await lk.aclose()
