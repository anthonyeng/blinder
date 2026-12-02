"""Client configuration, LiveKit tokens (the server mints them; the phone holds no key), and the
dashboard's door to the LL-HLS replay output (docs/STREAMING.md)."""

from __future__ import annotations

import re
import secrets
import time
import uuid
from datetime import timedelta
from typing import Any

import httpx
import jwt
from fastapi import APIRouter, HTTPException, Request, Response
from pydantic import BaseModel
from sqlalchemy import select

from blinder.api.deps import Admin, AnyAuth, ServicesDep
from blinder.config import LANGUAGES, Settings
from blinder.db.models import User
from blinder.ingest.rooms import person_room

router = APIRouter(prefix="/api")

PHONE_TOKEN_TTL = timedelta(hours=6)
VIEWER_TOKEN_TTL = timedelta(hours=6)


@router.get("/config")
async def config(who: AnyAuth, services: ServicesDep) -> dict[str, Any]:
    s = services.settings
    return {
        "mode": s.mode,
        # "livekit" | "http" | "livekit+http" (cloud mode with LiveKit Cloud: video AND frames)
        "stream": s.stream_mode,
        "livekit_url": s.livekit_url_for_clients,
        # A phone publishes into its own account's room (the token names it too); the dashboard
        # asks for one account's room when it watches it.
        "room": person_room(who.user_id) if who.user_id is not None else None,
        "languages": list(LANGUAGES),
        "retention_seconds": s.retention_seconds,
        "max_kept_fps": s.max_kept_fps,
        "tts": "elevenlabs" if services.pipeline.tts_on else "device",
        "door_alerts": True,
        "confidence_threshold": s.confidence_threshold,
    }


def livekit_token(
    settings: Settings,
    identity: str,
    room: str,
    *,
    publish: bool,
    hidden: bool = False,
    ttl: timedelta = VIEWER_TOKEN_TTL,
) -> dict[str, Any]:
    """A LiveKit token for ONE person room: a phone publishes (video + data, cannot subscribe), a
    viewer only subscribes (cannot publish anything). The room is in the signed token, so the
    holder can join that room and no other. Signed here with PyJWT (HS256, the claims LiveKit's
    AccessToken writes), so the API never imports the LiveKit SDK to hand out a token: cloud
    mode, on 512 MB, only signs tokens for LiveKit Cloud."""
    now = int(time.time())
    claims = {
        "name": identity,
        "video": {
            "roomJoin": True,
            "room": room,
            "canPublish": publish,
            "canSubscribe": not publish,
            "canPublishData": publish,
            "canUpdateOwnMetadata": False,
            "hidden": hidden,
        },
        "sub": identity,
        "iss": settings.livekit_api_key,
        "nbf": now,
        "exp": now + int(ttl.total_seconds()),
    }
    token = jwt.encode(claims, settings.livekit_api_secret.get_secret_value(), algorithm="HS256")
    return {
        "url": settings.livekit_url_for_clients,
        "token": token,
        "room": room,
        "identity": identity,
        # The LL-HLS backup/replay player exists only where the server reads the video (full mode).
        "hls": settings.hls_available,
    }


def require_live_video(settings: Settings) -> None:
    """409 when there is no LiveKit to join: cloud mode without LiveKit Cloud."""
    if settings.mode == "cloud" and not settings.live_video:
        raise HTTPException(409, "live video is off: no LiveKit Cloud is configured on this server")


def require_hls(settings: Settings) -> None:
    """404 where there is no LL-HLS output (lite and cloud mode: no server-side reader)."""
    if not settings.hls_available:
        raise HTTPException(404, "no replay on this server")


class TokenBody(BaseModel):
    user_id: uuid.UUID | None = None  # the dashboard: which account's room to watch


@router.post("/livekit/token")
async def phone_or_team_token(
    who: AnyAuth,
    services: ServicesDep,
    user_id: uuid.UUID | None = None,
    body: TokenBody | None = None,
) -> dict[str, Any]:
    """A phone: publish into its own account's room. The dashboard (admin): watch the room of the
    account `user_id` (query or JSON body), which must exist."""
    s = services.settings
    require_live_video(s)
    if who.kind == "device":
        assert who.user_id is not None
        return livekit_token(
            s, f"phone-{who.device_id}", person_room(who.user_id), publish=True, ttl=PHONE_TOKEN_TTL
        )
    user_id = user_id or (body.user_id if body is not None else None)
    if user_id is None:
        raise HTTPException(422, "user_id is required: which account's camera to watch")
    async with services.db.session() as db:
        if (await db.execute(select(User.id).where(User.id == user_id))).scalar_one_or_none() is None:
            raise HTTPException(404, "no such account")
    return livekit_token(s, f"dashboard-{secrets.token_hex(4)}", person_room(user_id), publish=False)


# --- LL-HLS replay / fallback (MediaMTX, fed by blinder.ingest.hls_bridge) -------------------------
# MediaMTX listens on 127.0.0.1 only, so these routes are the one way a browser reaches an
# account's HLS stream: this admin-only one, and the family one (routes/family.py, linked people).
# MediaMTX opens a session on each master playlist (a cookie check, then an hlsSession cookie)
# and puts ?session=<id> on the media URLs; we hold that session here.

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
async def live_hls(
    user_id: uuid.UUID, name: str, request: Request, _: Admin, services: ServicesDep
) -> Response:
    """An account's LL-HLS playlist or media segment (60-second window), for replay and as the
    fallback player when WebRTC can't connect. 404 while that account's phone is not streaming,
    and always in lite and cloud mode (no HLS output there)."""
    require_hls(services.settings)
    return await proxy_hls(user_id, name, request.url.query)


async def proxy_hls(user_id: uuid.UUID, name: str, query: str) -> Response:
    """One account's playlist or segment from MediaMTX. The caller has checked who may see it."""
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
