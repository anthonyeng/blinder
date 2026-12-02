"""Remove phones from their account's LiveKit room (`person-<account id>`) when the account signs
out, is disabled or is deleted.

Their LiveKit token would otherwise keep working until it expires (6 h). Best effort: a phone
that is not in the room right now is simply skipped. The ingest process also stops reading a
phone's video as soon as its token is no longer valid (see LiveKitSource).
"""

from __future__ import annotations

import uuid

from blinder.config import Settings
from blinder.ingest.rooms import http_url, person_room
from blinder.logs import get_logger

log = get_logger(__name__)


async def remove_phones(settings: Settings, user_id: uuid.UUID, device_ids: list[uuid.UUID]) -> None:
    """Take `user_id`'s phones `device_ids` out of that account's room."""
    if settings.is_lite or not device_ids:
        return  # lite mode has no LiveKit: the phone uploads frames over HTTP with its token
    from livekit import api

    room = person_room(user_id)
    lk = api.LiveKitAPI(
        http_url(settings.livekit_url),
        settings.livekit_api_key,
        settings.livekit_api_secret.get_secret_value(),
    )
    try:
        for device_id in device_ids:
            try:
                await lk.room.remove_participant(
                    api.RoomParticipantIdentity(room=room, identity=f"phone-{device_id}")
                )
                log.info("livekit.phone_removed", device_id=str(device_id))
            except Exception as exc:  # not in the room right now (the usual case), or LiveKit is down
                log.debug("livekit.phone_not_removed", device_id=str(device_id), reason=str(exc)[:120])
    finally:
        await lk.aclose()
