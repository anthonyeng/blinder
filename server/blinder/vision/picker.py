"""The server's FINAL frame pick (the phone's Metal filter is only a quick first pass).

Rules, in order:
1. Reject frames that are too dark to show anything or too blurry to read.
2. Reject repeats: frames too similar to the last kept frame...
3. ...unless nothing was kept for `heartbeat_seconds`, so "what's in front of me now?"
   always has a fresh frame even when standing still.
   (And never two kept frames closer than half a slot.)
4. Among the frames that pass during one time slot (1 / max_kept_fps seconds), keep
   the single best one (sharpest, most informative, most new). So at most ~1 frame/s.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import datetime
from typing import Any

import numpy.typing as npt

from blinder.vision.quality import FrameQuality, Image, analyze, novelty


@dataclass(frozen=True)
class PickerConfig:
    max_kept_fps: float = 1.0
    min_sharpness: float = 40.0
    min_brightness: float = 0.06
    min_novelty: float = 0.04
    heartbeat_seconds: float = 5.0


@dataclass
class Candidate:
    image: Image
    captured_at: datetime
    quality: FrameQuality
    novelty: float
    score: float
    phone_scores: dict[str, Any] | None = None


@dataclass
class PickerStats:
    seen: int = 0
    kept: int = 0
    rejected: dict[str, int] = field(default_factory=lambda: {"dark": 0, "blurry": 0, "repeat": 0})


def quality_score(q: FrameQuality, new: float) -> float:
    """0..1, higher is better. Sharpness matters most, then detail, then novelty."""
    sharp = min(1.0, q.sharpness / 300.0)
    detail = min(1.0, q.informativeness * 5.0)
    fresh = min(1.0, new * 5.0)
    score = 0.5 * sharp + 0.3 * detail + 0.2 * fresh
    if q.brightness < 0.15 or q.brightness > 0.95:
        score *= 0.7  # usable, but a better-exposed frame should win the slot
    return score


class FramePicker:
    def __init__(self, config: PickerConfig | None = None) -> None:
        self.config = config or PickerConfig()
        self.stats = PickerStats()
        self._last_kept_thumb: npt.NDArray[Any] | None = None
        self._last_kept_at: datetime | None = None
        self._slot_start: datetime | None = None
        self._best: Candidate | None = None

    @property
    def slot_seconds(self) -> float:
        return 1.0 / self.config.max_kept_fps

    def offer(
        self, image: Image, captured_at: datetime, phone_scores: dict[str, Any] | None = None
    ) -> tuple[Candidate | None, str]:
        """Look at one frame. Returns (frame to keep now or None, what happened to THIS frame).

        The kept frame (if any) is the winner of the slot that just closed, which can be an
        earlier frame than the one passed in.
        """
        kept = self.flush(captured_at)
        self.stats.seen += 1
        q = analyze(image)

        if q.brightness < self.config.min_brightness:
            return kept, self._reject("dark")
        if q.sharpness < self.config.min_sharpness:
            return kept, self._reject("blurry")

        # Two kept frames never sit closer than half a slot (the winner of one slot can be its last
        # frame and the next slot's winner its first frame).
        if self._last_kept_at is not None and (
            (captured_at - self._last_kept_at).total_seconds() < 0.5 * self.slot_seconds
        ):
            return kept, "too-soon"

        new = novelty(q.thumb, self._last_kept_thumb)
        stale = self._last_kept_at is None or (
            (captured_at - self._last_kept_at).total_seconds() >= self.config.heartbeat_seconds
        )
        if new < self.config.min_novelty and not stale:
            return kept, self._reject("repeat")

        candidate = Candidate(image, captured_at, q, new, quality_score(q, new), phone_scores)
        if self._best is None:
            self._slot_start = captured_at
            self._best = candidate
            return kept, "candidate"
        if candidate.score > self._best.score:
            self._best = candidate
            return kept, "candidate"
        return kept, "lost-slot"

    def flush(self, now: datetime) -> Candidate | None:
        """Close the current slot if its time is up and return its winner."""
        if self._best is None or self._slot_start is None:
            return None
        if (now - self._slot_start).total_seconds() < self.slot_seconds:
            return None
        winner = self._best
        self._best = None
        self._slot_start = None
        self._last_kept_thumb = winner.quality.thumb
        self._last_kept_at = winner.captured_at
        self.stats.kept += 1
        return winner

    def _reject(self, reason: str) -> str:
        self.stats.rejected[reason] = self.stats.rejected.get(reason, 0) + 1
        return reason
