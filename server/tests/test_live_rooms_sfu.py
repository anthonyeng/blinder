"""One room per person, against a real LiveKit server (the `livekit-server` binary, started here on
spare ports with its own key; skipped when it is not installed, e.g. in CI).

Two people (A, B), each with their family member and a phone streaming video and `detections`
packets. Tokens come from the real API routes. What each viewer can join and receive is decided
by the SFU, not by the browser:

- the family member of A receives A's camera and A's packets, and never anything of B's;
- the team dashboard watching B gets B only;
- the family viewer is hidden (the phone does not see it) and cannot send anything into the room;
- the server's readers (ingest, verifier, HLS bridge) find both rooms through ListRooms and, in
  each, see only that person's phone.
"""

from __future__ import annotations

import asyncio
import contextlib
import json
import shutil
import socket
import subprocess
import time
from collections.abc import AsyncIterator, Iterator
from typing import Any

import httpx
import pytest
from pydantic import SecretStr

from blinder.api.app import create_app
from blinder.config import Settings
from blinder.ingest import rooms as rooms_module
from blinder.ingest.rooms import PhonePresence, RoomFollower, reader_token, stay_while_phones

pytestmark = [
    pytest.mark.integration,
    pytest.mark.skipif(shutil.which("livekit-server") is None, reason="livekit-server is not installed"),
]

KEY, SECRET = "testkey", "t" * 48
A_FAMILY = {"name": "Nadia Haddad", "email": "nadia@example.com", "password": "family-pass-1"}
A_PERSON = {"name": "Georges Haddad", "email": "georges@example.com", "password": "person-pass-1"}
B_FAMILY = {"name": "Rima Khoury", "email": "rima@example.com", "password": "family-pass-2"}
B_PERSON = {"name": "Elias Khoury", "email": "elias@example.com", "password": "person-pass-2"}


def _free_port(kind: int = socket.SOCK_STREAM) -> int:
    with socket.socket(socket.AF_INET, kind) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


@pytest.fixture(scope="module")
def sfu(tmp_path_factory: pytest.TempPathFactory) -> Iterator[str]:
    """A throwaway LiveKit server on 127.0.0.1 (not the stack's 7880), with its own key."""
    port, tcp, udp = _free_port(), _free_port(), _free_port(socket.SOCK_DGRAM)
    config = tmp_path_factory.mktemp("livekit") / "livekit.yaml"
    config.write_text(
        f"port: {port}\nbind_addresses: ['127.0.0.1']\n"
        f"rtc:\n  tcp_port: {tcp}\n  udp_port: {udp}\n  use_external_ip: false\n"
        f"keys:\n  {KEY}: {SECRET}\n"
        "room:\n  auto_create: true\n  empty_timeout: 20\n"
        "logging:\n  level: warn\n"
    )
    binary = shutil.which("livekit-server")
    assert binary is not None
    with (config.parent / "livekit.log").open("w") as log:
        proc = subprocess.Popen(  # noqa: S603 - our own binary, our own arguments
            [binary, "--config", str(config), "--node-ip", "127.0.0.1"], stdout=log, stderr=log
        )
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            with contextlib.suppress(OSError), socket.create_connection(("127.0.0.1", port), timeout=0.5):
                break
            time.sleep(0.2)
        else:
            proc.kill()
            pytest.skip("livekit-server did not start")
        yield f"ws://127.0.0.1:{port}"
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()


@pytest.fixture
def settings(settings: Settings, sfu: str) -> Settings:
    return settings.model_copy(
        update={"livekit_url": sfu, "livekit_api_key": KEY, "livekit_api_secret": SecretStr(SECRET)}
    )


@pytest.fixture
async def client(services: Any) -> AsyncIterator[httpx.AsyncClient]:
    app = create_app(services.settings, services=services)
    async with app.router.lifespan_context(app):
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as c:
            yield c


async def _family_with_person(
    client: httpx.AsyncClient, family: dict[str, str], person: dict[str, str]
) -> str:
    client.cookies.clear()
    assert (await client.post("/api/family/register", json=family)).status_code == 201
    r = await client.post("/api/family/people", json={**person, "relationship": "parent"})
    assert r.status_code == 201, r.text
    return str(r.json()["id"])


async def _phone_token(client: httpx.AsyncClient, person: dict[str, str]) -> dict[str, str]:
    r = await client.post(
        "/api/account/signin",
        json={"email": person["email"], "password": person["password"], "device_name": "iPhone"},
    )
    headers = {"Authorization": f"Bearer {r.json()['token']}"}
    token: dict[str, str] = (await client.post("/api/livekit/token", headers=headers)).json()
    return token


class Phone:
    """Publishes a `camera` video track and `detections` packets, like the iPhone app."""

    def __init__(self, rtc: Any, identity: str) -> None:
        self.rtc = rtc
        self.identity = identity
        self.room = rtc.Room()
        self.received: list[tuple[str | None, str]] = []  # (sender, topic) of data it got
        self._task: asyncio.Task[None] | None = None

        @self.room.on("data_received")
        def _on_data(packet: Any) -> None:
            sender = packet.participant.identity if packet.participant else None
            self.received.append((sender, packet.topic))

    async def start(self, url: str, token: str) -> None:
        rtc = self.rtc
        await self.room.connect(url, token, options=rtc.RoomOptions(auto_subscribe=False))
        source = rtc.VideoSource(64, 64)
        track = rtc.LocalVideoTrack.create_video_track("camera", source)
        await self.room.local_participant.publish_track(
            track, rtc.TrackPublishOptions(source=rtc.TrackSource.SOURCE_CAMERA)
        )

        async def pump() -> None:
            frame = rtc.VideoFrame(64, 64, rtc.VideoBufferType.RGBA, bytes(64 * 64 * 4))
            n = 0
            while True:
                source.capture_frame(frame)
                if n % 6 == 0:
                    packet = {"t": int(time.time() * 1000), "lang": "en", "items": [], "from": self.identity}
                    await self.room.local_participant.publish_data(
                        json.dumps(packet), reliable=False, topic="detections"
                    )
                n += 1
                await asyncio.sleep(1 / 30)

        self._task = asyncio.create_task(pump())

    async def stop(self) -> None:
        if self._task:
            self._task.cancel()
        await self.room.disconnect()


class Viewer:
    """Joins with a viewer token and records every track and packet the SFU hands it."""

    def __init__(self, rtc: Any) -> None:
        self.rtc = rtc
        self.room = rtc.Room()
        self.tracks: set[str] = set()
        self.senders: set[str] = set()
        self.payloads: list[dict[str, Any]] = []

        @self.room.on("track_subscribed")
        def _on_track(track: Any, publication: Any, participant: Any) -> None:
            self.tracks.add(participant.identity)

        @self.room.on("data_received")
        def _on_data(packet: Any) -> None:
            if packet.participant is not None:
                self.senders.add(packet.participant.identity)
            with contextlib.suppress(ValueError):
                self.payloads.append(json.loads(bytes(packet.data)))

    async def join(self, url: str, token: str) -> None:
        await self.room.connect(url, token, options=self.rtc.RoomOptions(auto_subscribe=True))

    def participants(self) -> set[str]:
        return {p.identity for p in self.room.remote_participants.values()}


async def test_a_family_member_receives_only_their_persons_video_and_packets(
    client: httpx.AsyncClient, services: Any, sfu: str, monkeypatch: pytest.MonkeyPatch
) -> None:
    from livekit import rtc

    person_b = await _family_with_person(client, B_FAMILY, B_PERSON)
    person_a = await _family_with_person(client, A_FAMILY, A_PERSON)  # the client keeps A's family
    token_a, token_b = await _phone_token(client, A_PERSON), await _phone_token(client, B_PERSON)
    assert token_a["room"] != token_b["room"]
    phone_a, phone_b = Phone(rtc, token_a["identity"]), Phone(rtc, token_b["identity"])
    family_a, team_b = Viewer(rtc), Viewer(rtc)
    try:
        await phone_a.start(sfu, token_a["token"])
        await phone_b.start(sfu, token_b["token"])

        r = await client.post(f"/api/family/people/{person_a}/live-token")
        assert r.status_code == 200
        await family_a.join(sfu, r.json()["token"])
        assert (await client.post(f"/api/family/people/{person_b}/live-token")).status_code == 404

        client.cookies.clear()
        assert (await client.post("/api/auth/login", json={"password": "pw-for-tests"})).status_code == 200
        r = await client.post("/api/livekit/token", json={"user_id": person_b})
        await team_b.join(sfu, r.json()["token"])

        # The family viewer tries to talk into the room: its token cannot publish data.
        with contextlib.suppress(Exception):
            await family_a.room.local_participant.publish_data(b'{"items":[]}', topic="detections")
        await asyncio.sleep(3)

        assert family_a.tracks == {phone_a.identity}
        assert family_a.senders == {phone_a.identity}
        assert family_a.participants() == {phone_a.identity}
        assert {p.get("from") for p in family_a.payloads} == {phone_a.identity}
        assert team_b.tracks == {phone_b.identity} and team_b.senders == {phone_b.identity}
        assert phone_b.identity not in family_a.participants() | family_a.tracks | family_a.senders

        # Hidden: A's phone does not see the family viewer, and got nothing from it.
        assert family_a.room.local_participant.identity not in {
            p.identity for p in phone_a.room.remote_participants.values()
        }
        assert all(sender != family_a.room.local_participant.identity for sender, _ in phone_a.received)

        # The server's readers: ListRooms shows both person rooms with one publisher each (the
        # viewers publish nothing), and a reader joined to A's room sees A's phone only.
        monkeypatch.setattr(rooms_module, "LEAVE_AFTER_SECONDS", 1.0)
        seen: dict[str, set[str]] = {}

        async def session(room_name: str) -> None:
            room = rtc.Room()
            presence = PhonePresence()
            presence.watch(room)
            gone = asyncio.Event()
            room.on("disconnected", lambda *_: gone.set())
            await room.connect(sfu, reader_token(services.settings, "blinder-ingest", "ingest", room_name))
            seen[room_name] = {p.identity for p in room.remote_participants.values()}
            try:
                await stay_while_phones(room, presence, gone)
            finally:
                await room.disconnect()

        follower = RoomFollower(services.settings, session, "test")
        listed, publishing = await follower.poll()
        assert {token_a["room"], token_b["room"]} <= listed
        assert {token_a["room"], token_b["room"]} <= publishing
        follower.sync(listed, publishing)
        for _ in range(50):
            if len(seen) == 2:
                break
            await asyncio.sleep(0.1)
        assert seen[token_a["room"]] >= {phone_a.identity} and phone_b.identity not in seen[token_a["room"]]
        assert seen[token_b["room"]] >= {phone_b.identity} and phone_a.identity not in seen[token_b["room"]]

        # The phone leaves: the reader leaves its room too, so LiveKit can close it.
        await phone_a.stop()
        task = follower.tasks[token_a["room"]]
        await asyncio.wait_for(task, timeout=10)
        assert not follower.tasks[token_b["room"]].done()
        for t in follower.tasks.values():
            t.cancel()
    finally:
        for p in (phone_a, phone_b):
            with contextlib.suppress(Exception):
                await p.stop()
        for v in (family_a, team_b):
            with contextlib.suppress(Exception):
                await v.room.disconnect()
