"""The LL-HLS replay output (docs/STREAMING.md): the bridge's frame scaling and the API route that
is the only way a browser reaches MediaMTX (admin only, strict names)."""

from __future__ import annotations

import uuid

import httpx
import numpy as np
import pytest

from blinder.api.routes import streaming
from blinder.ingest.hls_bridge import HEIGHT, WIDTH, ffmpeg_command, to_i420
from tests.test_api import client, login, phone  # noqa: F401  (client is a fixture)


def _i420(width: int, height: int, y: int, u: int, v: int) -> bytes:
    cw, ch = (width + 1) // 2, (height + 1) // 2
    return bytes([y]) * (width * height) + bytes([u]) * (cw * ch) + bytes([v]) * (cw * ch)


def test_full_size_frames_pass_through_unchanged() -> None:
    frame = _i420(WIDTH, HEIGHT, 10, 20, 30)
    assert to_i420(frame, WIDTH, HEIGHT) == frame


def test_the_small_simulcast_layer_is_scaled_to_the_fixed_ffmpeg_size() -> None:
    out = np.frombuffer(to_i420(_i420(360, 640, 10, 20, 30), 360, 640), dtype=np.uint8)
    y, uv = WIDTH * HEIGHT, (WIDTH // 2) * (HEIGHT // 2)
    assert out.size == y + 2 * uv
    assert set(out[:y]) == {10} and set(out[y : y + uv]) == {20} and set(out[y + uv :]) == {30}


def test_each_account_gets_its_own_local_path() -> None:
    user = uuid.uuid4()
    cmd = ffmpeg_command(user)
    assert cmd[-1] == f"rtsp://127.0.0.1:8554/live/{user}"
    assert "h264_videotoolbox" in cmd


@pytest.mark.integration
async def test_hls_needs_the_dashboard_session(client: httpx.AsyncClient) -> None:  # noqa: F811
    path = f"/api/live/hls/{uuid.uuid4()}/index.m3u8"
    assert (await client.get(path)).status_code == 401
    # A phone may publish its own video but never watch any account's stream.
    assert (await client.get(path, headers=await phone(client))).status_code == 401


@pytest.mark.integration
@pytest.mark.parametrize("name", ["..%2Fetc%2Fpasswd", "index.txt", "a b.m3u8"])
async def test_hls_rejects_anything_but_playlists_and_segments(
    client: httpx.AsyncClient,  # noqa: F811
    name: str,
) -> None:
    await login(client)
    assert (await client.get(f"/api/live/hls/{uuid.uuid4()}/{name}")).status_code == 404
    assert (await client.get("/api/live/hls/not-a-uuid/index.m3u8")).status_code == 422


@pytest.mark.integration
async def test_hls_says_when_the_output_is_not_running(
    client: httpx.AsyncClient,  # noqa: F811
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    await login(client)
    monkeypatch.setattr(streaming, "MEDIAMTX_HLS", "http://127.0.0.1:9")  # nothing listens there
    monkeypatch.setattr(streaming, "_hls_client", None)
    monkeypatch.setattr(streaming, "_hls_sessions", {})
    r = await client.get(f"/api/live/hls/{uuid.uuid4()}/index.m3u8")
    assert r.status_code == 503
