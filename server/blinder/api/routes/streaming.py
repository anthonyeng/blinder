"""Client configuration, LiveKit tokens (the server mints them; the phone holds no key), and the
dashboard's door to the LL-HLS replay output (docs/STREAMING.md)."""

from __future__ import annotations

import re
import secrets
import uuid
from datetime import timedelta
from typing import Any

import httpx
from fastapi import APIRouter, HTTPException, Request, Response

from blinder.api.deps import Admin, AnyAuth, ServicesDep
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


# --- LL-HLS replay / fallback (MediaMTX, fed by blinder.ingest.hls_bridge) -------------------------
# MediaMTX listens on 127.0.0.1 only, so this admin-only route is the one way a browser reaches an
# account's HLS stream. MediaMTX opens a session on each master playlist (a cookie check, then an
# hlsSession cookie) and puts ?session=<id> on the media URLs; we hold that session here.

MEDIAMTX_HLS = "http://127.0.0.1:8888"
_HLS_NAME = re.compile(r"^[A-Za-z0-9_.-]{1,96}\.(m3u8|mp4|m4s)$")
_HLS_QUERY = re.compile(r"^[A-Za-z0-9_=&.-]{0,120}$")  # LL-HLS _HLS_msn / _HLS_part / _HLS_skip
_hls_sessions: dict[uuid.UUID, str] = {}
_hls_client: httpx.AsyncClient | None = None


def _client() -> httpx.AsyncClient:
    global _hls_client
    if _hls_client is None:
        _hls_client = httpx.AsyncClient(timeout=httpx.Timeout(12.0, connect=2.0), follow_redirects=False)
    return _hls_client


async def _open_hls(user_id: uuid.UUID) -> httpx.Response:
    """The master playlist, which opens a new MediaMTX session (remembered for the media URLs)."""
    r = await _client().get(
        f"{MEDIAMTX_HLS}/live/{user_id}/index.m3u8?cookieCheck=1", headers={"Cookie": "cookieCheck=1"}
    )
    for header in r.headers.get_list("set-cookie"):
        name, _, rest = header.partition("=")
        if name.strip() == "hlsSession":
            _hls_sessions[user_id] = rest.split(";", 1)[0]
    return r


@router.get("/live/hls/{user_id}/{name}")
async def live_hls(user_id: uuid.UUID, name: str, request: Request, _: Admin) -> Response:
    """An account's LL-HLS playlist or media segment (60-second window), for replay and as the
    fallback player when WebRTC can't connect. 404 while that account's phone is not streaming."""
    query = request.url.query
    if not _HLS_NAME.match(name) or not _HLS_QUERY.match(query):
        raise HTTPException(404, "not found")
    url = f"{MEDIAMTX_HLS}/live/{user_id}/{name}" + (f"?{query}" if query else "")
    try:
        if name == "index.m3u8":
            r = await _open_hls(user_id)
        elif "session=" in query:  # a media URL MediaMTX wrote: it names its own session
            r = await _client().get(url)
        else:
            session = _hls_sessions.get(user_id, "")
            r = await _client().get(url, headers={"Cookie": f"hlsSession={session}"})
            if r.status_code in (302, 401):  # the session expired: open a new one, once
                await _open_hls(user_id)
                session = _hls_sessions.get(user_id, "")
                r = await _client().get(url, headers={"Cookie": f"hlsSession={session}"})
    except httpx.HTTPError as exc:
        raise HTTPException(503, "the HLS output is not running") from exc
    if r.status_code != 200:
        raise HTTPException(404, "this account's phone is not streaming")
    return Response(
        content=r.content,
        media_type=r.headers.get("content-type", "application/octet-stream"),
        headers={"Cache-Control": r.headers.get("cache-control", "no-cache")},
    )
