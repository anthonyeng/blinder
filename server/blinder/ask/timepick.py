"""Cloud mode (no models): choose the frames Claude sees by time and intent alone.

Without OCR, an object detector or SigLIP 2 nothing can rank frames by what they show, so the
server sends Claude a few kept frames well spread over the moment the question is about, and
Claude reads the signs and finds the objects itself:

    window "now"            -> the newest frames of the last 8 s
    window "just"           -> spread over the last 30 s
    no time words           -> "what's around me": the last 30 s; read/find: spread over 2 min
    "earlier", "before"     -> spread over the whole memory (10 min)
    "2 minutes ago"         -> starting from that moment

The first pick is the anchor (the newest moment, or the middle of an "ago" window). Every next
pick is the frame farthest in time from the frames already picked (two picks are never the same
second), and among the frames about as far, the sharpest. There is no confidence score without
models: when nothing in the frames fits, Claude says the "I'm not sure" sentence itself
(SYSTEM_PROMPT_CLOUD), and the safety filter still checks every sentence.
"""

from __future__ import annotations

import time
import uuid
from datetime import datetime, timedelta

from sqlalchemy import select

from blinder.ask.confidence import FrameSignals
from blinder.ask.intent import QuestionAnalysis
from blinder.ask.search import (
    SAME_SCENE_SECONDS,
    FrameRecord,
    RankedFrame,
    SearchResult,
    frame_quality,
    rank_frame,
    recency_score,
)
from blinder.ask.timewords import JUST_SECONDS, TimeWindow
from blinder.db.models import Frame
from blinder.db.session import Database

# How many moments Claude sees, per time window. read/find questions get one more: the sign or the
# object may be in any of them, and Claude has to look for it.
FRAMES_PER_WINDOW = {"now": 2, "just": 3, "default": 3, "ago": 3, "earlier": 5}
EXTRA_FOR_SEARCH = 1
MAX_FRAMES = 6
DESCRIBE_RECENT_SECONDS = JUST_SECONDS  # "what's in front of me?" without time words: the last 30 s
NEAR_BEST_GAP = 0.75  # frames at least this share of the farthest gap away compete on sharpness
MAX_CANDIDATES = 600  # 10 minutes at 1 kept frame per second


def frame_budget(intent: str, kind: str) -> int:
    base = FRAMES_PER_WINDOW.get(kind, FRAMES_PER_WINDOW["default"])
    return min(MAX_FRAMES, base + (EXTRA_FOR_SEARCH if intent in ("read", "find") else 0))


def _quality(frame: FrameRecord) -> float:
    return frame_quality(frame.sharpness, frame.brightness)


def _seconds(a: datetime, b: datetime) -> float:
    return abs((a - b).total_seconds())


def _anchor(pool: list[FrameRecord], window: TimeWindow) -> FrameRecord:
    """The newest moment (the middle of the window for "2 minutes ago"); the sharpest frame of the
    couple of seconds around it."""
    if window.kind == "ago":
        center = window.since + (window.until - window.since) / 2
        moment = min(pool, key=lambda f: _seconds(f.captured_at, center)).captured_at
    else:
        moment = pool[-1].captured_at
    near = [f for f in pool if _seconds(f.captured_at, moment) < SAME_SCENE_SECONDS]
    return max(near, key=lambda f: (_quality(f), f.captured_at))


def pick_by_time(
    frames: list[FrameRecord], window: TimeWindow, intent: str, k: int | None = None
) -> list[FrameRecord]:
    """Up to k frames of `frames` (all inside `window`), well spread in time, oldest first."""
    if not frames:
        return []
    k = k if k is not None else frame_budget(intent, window.kind)
    pool = sorted(frames, key=lambda f: f.captured_at)
    if intent == "describe" and window.kind == "default":
        recent_from = pool[-1].captured_at - timedelta(seconds=DESCRIBE_RECENT_SECONDS)
        pool = [f for f in pool if f.captured_at >= recent_from]
    chosen = [_anchor(pool, window)]
    while len(chosen) < k:
        gaps = [
            (f, min(_seconds(f.captured_at, c.captured_at) for c in chosen))
            for f in pool
            if all(f.id != c.id for c in chosen)
        ]
        gaps = [(f, gap) for f, gap in gaps if gap >= SAME_SCENE_SECONDS]
        if not gaps:
            break  # every frame left shows a second already picked
        farthest = max(gap for _, gap in gaps)
        contenders = [(f, gap) for f, gap in gaps if gap >= NEAR_BEST_GAP * farthest]
        chosen.append(max(contenders, key=lambda c: (_quality(c[0]), c[1]))[0])
    return sorted(chosen, key=lambda f: f.captured_at)


def _signals(frame: FrameRecord, window: TimeWindow) -> FrameSignals:
    """Only what needs no model: sharpness/exposure and how recent the frame is."""
    return FrameSignals(
        semantic=0.0,
        text_match=0.0,
        object_match=0.0,
        has_text=False,
        ocr_confidence=0.0,
        text_quality=0.0,
        quality=_quality(frame),
        recency=recency_score(frame.captured_at, window),
    )


class TimeRetriever:
    """The cloud-mode Retriever: same `search` call, frames chosen by pick_by_time."""

    def __init__(self, db: Database) -> None:
        self.db = db

    async def search(
        self, analysis: QuestionAnalysis, window: TimeWindow, user_id: uuid.UUID
    ) -> SearchResult:
        t0 = time.perf_counter()
        query = (
            select(
                Frame.id,
                Frame.captured_at,
                Frame.image_key,
                Frame.width,
                Frame.height,
                Frame.sharpness,
                Frame.brightness,
                Frame.informativeness,
                Frame.ready_at,
            )
            .where(
                Frame.user_id == user_id,
                Frame.captured_at >= window.since,
                Frame.captured_at <= window.until,
            )
            .order_by(Frame.captured_at.desc())
            .limit(MAX_CANDIDATES)
        )
        async with self.db.session() as session:
            rows = (await session.execute(query)).all()
        records = [
            FrameRecord(
                id=row.id,
                captured_at=row.captured_at,
                image_key=row.image_key,
                width=row.width,
                height=row.height,
                ocr_text="",
                ocr_confidence=None,
                ocr_lines=[],
                objects=[],
                sharpness=row.sharpness,
                brightness=row.brightness,
                informativeness=row.informativeness,
                ready=row.ready_at is not None,
            )
            for row in rows
        ]
        picked = pick_by_time(records, window, analysis.intent)
        ranked = []
        for frame in picked:
            signals = _signals(frame, window)
            ranked.append(RankedFrame(frame, signals, rank_frame("describe", signals)))
        ranked.sort(key=lambda r: r.rank, reverse=True)
        return SearchResult(ranked, len(rows), {"search": (time.perf_counter() - t0) * 1000})
