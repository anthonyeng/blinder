"""Family panel logic that needs no database: the geofence (accuracy, margin, two clear fixes in a
row, silent first state), the "safe" filter and the plain summary, the day boundaries in the family's
time zone, and the phone's request bodies."""

from __future__ import annotations

import math
from datetime import UTC, date, datetime, timedelta

import pytest
from pydantic import ValidationError

from blinder.api.routes.device import LocationBody, ReplyBody, StatusBody
from blinder.api.routes.family_panel import MessageBody, PlaceBody, PlacePatchBody
from blinder.familypanel.geofence import Fix, Side, classify, distance_m, margin_m, replay
from blinder.familypanel.summary import (
    day_bounds,
    family_zone,
    has_activity,
    strip_safe,
    system_prompt,
    template_summary,
    today,
)

HOME = (33.8938, 35.5018)
T0 = datetime(2026, 12, 2, 10, 0, tzinfo=UTC)


def north(meters: float, accuracy: float | None = 10.0, minute: int = 0) -> Fix:
    """A fix `meters` north of HOME."""
    lat = HOME[0] + math.degrees(meters / 6_371_008.8)
    return Fix(lat, HOME[1], accuracy, T0 + timedelta(minutes=minute))


# ---------------------------------------------------------------------- geometry
def test_distance_is_metres() -> None:
    assert distance_m(*HOME, *HOME) == 0
    assert distance_m(HOME[0], HOME[1], north(500).latitude, HOME[1]) == pytest.approx(500, abs=0.5)
    # Beirut -> Byblos is about 32 km
    assert distance_m(33.8938, 35.5018, 34.1236, 35.6511) == pytest.approx(29_000, rel=0.15)


def test_classify_accounts_for_accuracy_and_margin() -> None:
    r = 150.0
    assert margin_m(r) == 30.0 and margin_m(50) == 25.0
    assert classify(north(100, 10), *HOME, r) is Side.INSIDE
    assert classify(north(145, 10), *HOME, r) is Side.UNSURE  # inside, but the circle pokes out
    assert classify(north(170, 10), *HOME, r) is Side.UNSURE  # outside, but within the margin
    assert classify(north(200, 10), *HOME, r) is Side.OUTSIDE  # 190 >= 150 + 30
    assert classify(north(200, 60), *HOME, r) is Side.UNSURE  # 140 < 180: could still be near
    assert classify(north(10, 600), *HOME, r) is Side.UNSURE  # too inaccurate to say anything
    # a very rough fix near the middle still counts as inside (accuracy capped at half the radius)
    assert classify(north(20, 300), *HOME, r) is Side.INSIDE
    assert classify(north(100, None), *HOME, r) is Side.INSIDE  # no accuracy: 25 m assumed


# ---------------------------------------------------------------------- hysteresis
def test_new_place_learns_its_state_silently() -> None:
    crossings = replay(None, [north(20, minute=0), north(30, minute=1)], *HOME, 150)
    assert len(crossings) == 1 and crossings[0].initial and crossings[0].inside


def test_two_clear_fixes_in_a_row_make_one_crossing() -> None:
    fixes = [north(400, minute=1), north(420, minute=2), north(430, minute=3), north(450, minute=4)]
    crossings = replay(True, fixes, *HOME, 150)
    assert [(c.inside, c.at, c.initial) for c in crossings] == [(False, T0 + timedelta(minutes=2), False)]


def test_one_wild_fix_is_not_a_crossing() -> None:
    fixes = [north(20, minute=1), north(900, minute=2), north(30, minute=3), north(900, minute=4)]
    assert replay(True, fixes, *HOME, 150) == []


def test_unsure_fixes_neither_count_nor_reset() -> None:
    fixes = [north(400, minute=1), north(170, minute=2), north(150, 500, minute=3), north(400, minute=4)]
    crossings = replay(True, fixes, *HOME, 150)
    assert len(crossings) == 1 and not crossings[0].inside and crossings[0].at == T0 + timedelta(minutes=4)


def test_walking_along_the_edge_says_nothing() -> None:
    fixes = [north(140 + (i % 3) * 15, 12, minute=i) for i in range(20)]  # 140..170 m
    assert replay(True, fixes, *HOME, 150) == []
    assert replay(False, fixes, *HOME, 150) == []


def test_leave_then_come_back_is_two_crossings() -> None:
    out = [north(500, minute=i) for i in range(1, 4)]
    back = [north(10, minute=i) for i in range(5, 8)]
    crossings = replay(True, out + back, *HOME, 150)
    assert [c.inside for c in crossings] == [False, True]


def test_same_answer_however_the_fixes_are_split() -> None:
    """The server replays only fixes after the last change: a crossing whose two fixes arrive in two
    requests is found on the second request."""
    first = replay(True, [north(500, minute=1)], *HOME, 150)
    assert first == []
    second = replay(True, [north(500, minute=1), north(520, minute=2)], *HOME, 150)
    assert len(second) == 1 and second[0].at == T0 + timedelta(minutes=2)


# ---------------------------------------------------------------------- the summary text
def test_strip_safe_removes_every_safe_sentence() -> None:
    text = (
        "Georges asked three questions in the morning. He got home safely at 18:10. "
        "Il est en sécurité. Il est rentré à la maison. هو بأمان. He was at Work until noon."
    )
    out = strip_safe(text)
    assert "safe" not in out.lower() and "sécurité" not in out and "بأمان" not in out
    assert out.startswith("Georges asked three questions") and out.endswith("He was at Work until noon.")
    assert "Il est rentré à la maison." in out
    assert strip_safe("Everything is safe.") == ""


def facts(**stats: object) -> dict[str, object]:
    base: dict[str, object] = {
        "questions": 0,
        "door_alerts": 0,
        "danger_alerts": 0,
        "notifications": 0,
        "places_visited": [],
        "messages": 0,
        "messages_to_person": 0,
        "messages_from_person": 0,
        "minutes_active": 0,
        "location_fixes": 0,
        "distance_km": 0.0,
    }
    base.update(stats)
    return {"person": "Georges", "day": "2026-12-02", "stats": base}


def test_template_summary_says_only_what_was_counted() -> None:
    assert template_summary(facts()) == "Nothing was recorded for Georges on this day."
    assert not has_activity(facts())
    text = template_summary(
        facts(
            questions=3,
            danger_alerts=1,
            minutes_active=42,
            first_active="09:05",
            last_active="18:40",
            location_fixes=40,
            places_visited=["Home", "Work"],
            messages=3,
            messages_to_person=2,
            messages_from_person=1,
        )
    )
    assert text.startswith("There was 1 danger alert.")
    assert "about 42 minutes between 09:05 and 18:40" in text and "asked 3 questions" in text
    assert "Places visited: Home, Work." in text and "2 messages sent to Georges, 1 reply." in text
    assert "safe" not in text.lower()


def test_prompt_forbids_safe_and_guessing_in_the_family_language() -> None:
    prompt = system_prompt("Georges", "fr")
    assert "in French" in prompt and "safe" in prompt and "Do not guess" in prompt
    assert "in English" in system_prompt("Georges", "xx")


def test_family_day_starts_at_local_midnight() -> None:
    zone = family_zone()
    start, end = day_bounds(date(2026, 12, 2), zone)
    assert end - start == timedelta(days=1)
    assert start.astimezone(zone).hour == 0 and start.tzinfo == UTC
    # 23:30 UTC on 12-01 is already 12-02 in Beirut (UTC+2)
    assert today(datetime(2026, 12, 1, 23, 30, tzinfo=UTC), zone) == date(2026, 12, 2)


# ---------------------------------------------------------------------- request bodies
def test_status_body_follows_the_contract() -> None:
    body = StatusBody.model_validate(
        {
            "battery_level": 0.62,
            "battery_state": "unplugged",
            "camera_on": True,
            "streaming": True,
            "thermal": "nominal",
            "network": "wifi",
            "app_version": "1.4 (27)",
            "something_new": 1,
        }
    )
    assert body.battery_level == 0.62 and body.network == "wifi"
    assert StatusBody.model_validate({"battery_level": -1}).battery_level is None  # iOS "unknown"
    for bad in ({"battery_level": 1.5}, {"battery_state": "dead"}, {"network": "5g"}, {"thermal": "hot"}):
        with pytest.raises(ValidationError):
            StatusBody.model_validate(bad)


def test_location_body_limits() -> None:
    point = {"latitude": 33.8938, "longitude": 35.5018, "accuracy_m": 12.0, "recorded_at": T0.isoformat()}
    assert len(LocationBody.model_validate({"points": [point] * 20}).points) == 20
    bad_cases: list[dict[str, object]] = [
        {"points": []},
        {"points": [point] * 21},
        {"points": [{**point, "latitude": 91}]},
        {"points": [{**point, "longitude": -181}]},
        {"points": [{**point, "accuracy_m": -1}]},
        {"points": [{**point, "recorded_at": "2026-12-02T15:40:00"}]},  # no time zone
    ]
    for bad in bad_cases:
        with pytest.raises(ValidationError):
            LocationBody.model_validate(bad)


def test_texts_are_1_to_500_characters() -> None:
    assert ReplyBody.model_validate({"text": "  Coming.  "}).text == "Coming."
    assert MessageBody.model_validate({"text": "x" * 500}).text == "x" * 500
    for model in (ReplyBody, MessageBody):
        for bad in ("", "   ", "x" * 501):
            with pytest.raises(ValidationError):
                model.model_validate({"text": bad})


def test_place_body_limits() -> None:
    ok = PlaceBody.model_validate({"name": "  Home  ", "latitude": 33.9, "longitude": 35.5})
    assert ok.name == "Home" and ok.radius_m == 150 and ok.kind == "other" and ok.notify_leave
    for bad in (
        {"name": "", "latitude": 1, "longitude": 1},
        {"name": "Home", "latitude": 1, "longitude": 1, "radius_m": 20},
        {"name": "Home", "latitude": 1, "longitude": 1, "radius_m": 2500},
        {"name": "Home", "latitude": 1, "longitude": 1, "kind": "castle"},
        {"name": "Home", "latitude": 1, "longitude": 1, "person_user_id": "x"},
    ):
        with pytest.raises(ValidationError):
            PlaceBody.model_validate(bad)
    assert PlacePatchBody.model_validate({"notify_leave": False}).model_dump(exclude_unset=True) == {
        "notify_leave": False
    }
