"""Left / arrived alerts for the family's places, from the phone's location fixes.

A phone fix is never exact: it comes with an accuracy (the radius of the circle the phone is
probably in), and indoors or between tall buildings it jumps. So a place is only "left" or
"arrived at" when the fixes are clear about it, twice in a row:

- clearly INSIDE:  the fix is well within the circle: distance + accuracy (at most half the radius)
  <= radius
- clearly OUTSIDE: even the nearest point of the accuracy circle is beyond the radius plus a margin
  (max(25 m, 20 % of the radius)): distance - accuracy >= radius + margin
- anything else (near the edge, or a fix less accurate than 500 m) says nothing.

The band between "inside" and "outside" is the hysteresis: a person walking along the edge of the
circle does not make an alert per step. A crossing needs CONFIRM_FIXES clear fixes in a row on the
new side (fixes that say nothing are skipped; a clear fix on the old side starts the count again).
A new place (or one that was moved) learns its first state silently, so "Save where Georges is now"
does not say "Georges arrived".
"""

from __future__ import annotations

import math
from collections.abc import Iterable
from dataclasses import dataclass
from datetime import datetime
from enum import Enum

EARTH_RADIUS_M = 6_371_008.8
CONFIRM_FIXES = 2
MAX_USEFUL_ACCURACY_M = 500.0
DEFAULT_ACCURACY_M = 25.0  # a fix without an accuracy is treated as a typical outdoor GPS fix
MIN_MARGIN_M = 25.0
MARGIN_SHARE = 0.20


class Side(Enum):
    INSIDE = "inside"
    OUTSIDE = "outside"
    UNSURE = "unsure"


@dataclass(frozen=True)
class Fix:
    latitude: float
    longitude: float
    accuracy_m: float | None
    recorded_at: datetime


@dataclass(frozen=True)
class Crossing:
    """The place's state changed at `at` (the fix that confirmed it). `initial` = the first state a
    new place learned: stored, never announced."""

    inside: bool
    at: datetime
    fix: Fix
    initial: bool = False


def distance_m(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    """Great-circle distance in metres (haversine)."""
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp = p2 - p1
    dl = math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * EARTH_RADIUS_M * math.asin(min(1.0, math.sqrt(a)))


def margin_m(radius_m: float) -> float:
    return max(MIN_MARGIN_M, MARGIN_SHARE * radius_m)


def classify(fix: Fix, center_lat: float, center_lon: float, radius_m: float) -> Side:
    accuracy = DEFAULT_ACCURACY_M if fix.accuracy_m is None else max(0.0, fix.accuracy_m)
    if accuracy > MAX_USEFUL_ACCURACY_M:
        return Side.UNSURE
    d = distance_m(fix.latitude, fix.longitude, center_lat, center_lon)
    if d + min(accuracy, radius_m / 2) <= radius_m:
        return Side.INSIDE
    if d - accuracy >= radius_m + margin_m(radius_m):
        return Side.OUTSIDE
    return Side.UNSURE


def replay(
    is_inside: bool | None,
    fixes: Iterable[Fix],
    center_lat: float,
    center_lon: float,
    radius_m: float,
    confirm: int = CONFIRM_FIXES,
) -> list[Crossing]:
    """Run the fixes (oldest first) through the place's state, starting from `is_inside`, and
    return every confirmed change. Only fixes after the last change should be passed in: the
    result is then the same however the fixes were split into requests."""
    state = is_inside
    streak_side: Side | None = None
    streak = 0
    crossings: list[Crossing] = []
    for fix in fixes:
        side = classify(fix, center_lat, center_lon, radius_m)
        if side is Side.UNSURE:
            continue
        inside = side is Side.INSIDE
        if state is None:
            # A new place: the first clear fix sets its state, without an alert.
            state = inside
            crossings.append(Crossing(inside, fix.recorded_at, fix, initial=True))
            streak_side, streak = None, 0
            continue
        if inside == state:
            streak_side, streak = None, 0
            continue
        if streak_side is side:
            streak += 1
        else:
            streak_side, streak = side, 1
        if streak >= confirm:
            state = inside
            crossings.append(Crossing(inside, fix.recorded_at, fix))
            streak_side, streak = None, 0
    return crossings
