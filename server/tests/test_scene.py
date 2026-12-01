"""Item detection, server side: Claude's "what's around" check, the phone's focus list,
which accounts are watched, and the ingest forwarding the phone's detections."""

from __future__ import annotations

import uuid
from typing import Any

import pytest

from blinder.api.events import EventHub
from blinder.bus import DETECTIONS
from blinder.scene import DEFAULT_FOCUS, VOCABULARY, where
from tests.conftest import TEST_ACCOUNT


def test_vocabulary_is_complete_in_three_languages() -> None:
    assert len(VOCABULARY) >= 100 and set(DEFAULT_FOCUS) <= set(VOCABULARY)
    for item in VOCABULARY.values():
        assert item["en"] and item["fr"] and item["ar"], item["id"]


def test_where_from_a_box() -> None:
    assert where([0.0, 0.2, 0.2, 0.9]) == "left"
    assert where([0.4, 0.2, 0.6, 0.9]) == "ahead"
    assert where([0.8, 0.2, 1.0, 0.9]) == "right"
    assert where(None) == "around"


def test_only_watched_accounts_are_checked() -> None:
    hub = EventHub()
    a, b = hub.subscribe(), hub.subscribe()
    hub.watch(a, TEST_ACCOUNT)
    hub.watch(b, TEST_ACCOUNT)
    assert hub.watched_accounts() == {TEST_ACCOUNT}
    hub.watch(a, None)
    hub.unsubscribe(b)
    assert hub.watched_accounts() == set()


@pytest.mark.integration
async def test_claude_scene_check_is_filtered_and_in_the_phone_language(
    services: Any, make_frame: Any, monkeypatch: pytest.MonkeyPatch
) -> None:
    calls: list[dict[str, Any]] = []

    async def fake_json_task(**kw: Any) -> dict[str, Any]:
        calls.append(kw)
        return {
            "summary": "Une porte devant vous. Le passage est sûr.",
            "items": [
                {"name": "porte", "where": "ahead", "id": "door"},
                {"name": "chemin sûr", "where": "ahead", "id": None},
            ],
            "focus": ["door", "not-a-real-id", "stairs"],
        }

    monkeypatch.setattr(services.llm, "json_task", fake_json_task)
    await make_frame(seconds_ago=2)
    services.scene.on_detections(
        {
            "user_id": str(TEST_ACCOUNT),
            "lang": "fr",
            "items": [{"id": "door", "conf": 0.8, "box": [0.4, 0, 0.6, 1]}],
        }
    )

    scene = await services.scene.check(TEST_ACCOUNT)

    assert scene is not None and scene["language"] == "fr"
    assert scene["summary"] == "Une porte devant vous."  # the sentence saying "sûr" never reaches the family
    assert [i["name"] for i in scene["items"]] == ["porte"]
    assert scene["focus"] == ["door", "stairs"]
    assert calls[0]["image_b64"] and "Write in French" in calls[0]["user_text"]
    assert "door (ahead, 0.80)" in calls[0]["user_text"]


@pytest.mark.integration
async def test_no_scene_without_a_recent_frame_or_without_claude(services: Any, make_frame: Any) -> None:
    assert await services.scene.check(TEST_ACCOUNT) is None  # nothing filmed yet
    await make_frame(seconds_ago=300)  # too old to describe as "now"
    assert await services.scene.check(TEST_ACCOUNT) is None
    await make_frame(seconds_ago=1)
    services.llm.available = False
    assert await services.scene.check(TEST_ACCOUNT) is None


@pytest.mark.integration
async def test_the_phone_gets_claudes_focus_or_the_default(services: Any) -> None:
    import httpx

    from blinder.api.app import create_app
    from tests.test_api import phone

    app = create_app(services.settings, services=services)
    async with (
        app.router.lifespan_context(app),
        httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client,
    ):
        headers = await phone(client)
        first = (await client.get("/api/vocabulary", headers=headers)).json()
        assert first == {"focus": DEFAULT_FOCUS, "updated_at": None}
        services.scene.on_scene(
            {"user_id": str(TEST_ACCOUNT), "at": "2026-10-22T10:00:00Z", "focus": ["keys", "wallet"]}
        )
        later = (await client.get("/api/vocabulary", headers=headers)).json()
        assert later == {"focus": ["keys", "wallet"], "updated_at": "2026-10-22T10:00:00Z"}
        assert (await client.get("/api/vocabulary")).status_code == 401


async def test_ingest_forwards_one_detection_packet_per_second(settings: Any) -> None:
    from blinder.ingest.livekit_source import LiveKitSource, PhoneLink

    published: list[tuple[str, dict[str, Any]]] = []

    class Bus:
        async def publish(self, topic: str, message: dict[str, Any], key: str | None = None) -> None:
            published.append((topic, message))

    class Ingest:
        bus = Bus()

    source = LiveKitSource(settings, Ingest(), None)  # type: ignore[arg-type]
    phone = PhoneLink("phone-x", device_id=uuid.uuid4(), user_id=TEST_ACCOUNT)
    packet = {
        "t": 1,
        "lang": "ar",
        "items": [{"id": "chair", "conf": 0.9, "box": [0, 0, 1, 1], "src": "yolo"}],
    }
    for _ in range(5):
        source._forward_detections(phone, packet)
    import asyncio

    await asyncio.sleep(0)
    assert len(published) == 1 and published[0][0] == DETECTIONS
    assert published[0][1]["user_id"] == str(TEST_ACCOUNT) and published[0][1]["lang"] == "ar"
