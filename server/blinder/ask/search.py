"""Hybrid search: find the frames that answer a question.

Only frames of the asking account are ever considered (user_id), in PostgreSQL and in Qdrant.
Three sources are combined for every frame inside the time window:
  1. PostgreSQL  - full-text search (blinder_multi config) + trigram similarity on OCR text
  2. Qdrant      - meaning: SigLIP 2 text embedding of the question vs image embeddings
  3. Frame data  - detected objects, sharpness/brightness, and how recent the frame is
Each frame gets a rank (per intent); the top 3 go to Claude. For "read" and "find" the three
are different moments (no two near-identical frames of one scene): if the best guess is wrong,
Claude still sees the next candidates and can tell.
"""

from __future__ import annotations

import math
import time
import uuid
from dataclasses import dataclass, field
from datetime import datetime
from typing import TYPE_CHECKING, Any, Protocol

from sqlalchemy import text

from blinder.ask.confidence import FrameSignals, text_prominence, text_quality
from blinder.ask.intent import QuestionAnalysis
from blinder.ask.timewords import TimeWindow
from blinder.db.session import Database
from blinder.logs import get_logger

if TYPE_CHECKING:  # qdrant_client stays unimported in cloud mode
    from blinder.storage.vectors import VectorStore

log = get_logger(__name__)

TOP_K = 3
MAX_CANDIDATES = 600  # 10 minutes at 1 kept frame per second
SAME_SCENE_COSINE = 0.9  # two frames this similar (SigLIP 2 image vectors) show the same scene
SAME_SCENE_SECONDS = 2.0  # without vectors: frames this close in time count as the same scene
DIVERSE_POOL = 12  # how many top-ranked frames the scene check looks through

_FRAMES_SQL = text(
    """
    SELECT id, captured_at, image_key, width, height, ocr_text, ocr_confidence, ocr_lines, objects,
           sharpness, brightness, informativeness, ready_at,
           CASE WHEN :q = '' THEN 0
                ELSE ts_rank_cd(ocr_tsv, websearch_to_tsquery('blinder_multi', :q)) END AS fts,
           CASE WHEN cardinality(CAST(:kws AS text[])) = 0 OR ocr_text = '' THEN 0
                ELSE (SELECT max(word_similarity(unaccent(k), unaccent(ocr_text)))
                      FROM unnest(CAST(:kws AS text[])) AS k) END AS trgm
    FROM frames
    WHERE user_id = :user_id AND captured_at BETWEEN :since AND :until
    ORDER BY captured_at DESC
    LIMIT :limit
    """
)


class TextEmbedder(Protocol):
    def embed_text(self, text: str) -> list[float]: ...
    def match_probability(self, cosine: float) -> float: ...


@dataclass
class FrameRecord:
    id: uuid.UUID
    captured_at: datetime
    image_key: str
    width: int
    height: int
    ocr_text: str
    ocr_confidence: float | None
    ocr_lines: list[dict[str, Any]]
    objects: list[dict[str, Any]]
    sharpness: float
    brightness: float
    informativeness: float
    ready: bool


@dataclass
class RankedFrame:
    frame: FrameRecord
    signals: FrameSignals
    rank: float


@dataclass
class SearchResult:
    frames: list[RankedFrame]  # top 3, best first
    candidates: int  # frames inside the window
    timings_ms: dict[str, float] = field(default_factory=dict)

    @property
    def best(self) -> RankedFrame | None:
        return self.frames[0] if self.frames else None


def frame_quality(sharpness: float, brightness: float) -> float:
    q = min(1.0, sharpness / 300.0)
    if brightness < 0.15 or brightness > 0.95:
        q *= 0.7
    return q


def recency_score(captured_at: datetime, window: TimeWindow) -> float:
    """1.0 for the newest moment of interest, halving every `half_life` seconds away from it."""
    if window.kind == "ago":
        center = window.since + (window.until - window.since) / 2
        distance = abs((captured_at - center).total_seconds())
    else:
        distance = max(0.0, (window.until - captured_at).total_seconds())
    return math.pow(0.5, distance / max(1.0, window.half_life))


def rank_frame(intent: str, s: FrameSignals, needs_subject: bool = False, has_targets: bool = False) -> float:
    """Order the frames of the window for one question (higher first). Not a confidence."""
    if intent == "describe":
        return 0.55 * s.recency + 0.45 * s.quality
    if intent == "read" and needs_subject:
        return 0.5 * s.text_match + 0.2 * s.text_quality + 0.1 * s.semantic_rank + 0.2 * s.recency
    if intent == "read":
        # a sign = real words, written big; recency decides between signs
        return (
            0.3 * s.text_quality
            + 0.25 * s.text_prominence
            + 0.15 * s.text_match
            + 0.1 * s.semantic_rank
            + 0.2 * s.recency
        )
    # find: the detector and SigLIP 2 are two independent witnesses; a frame both agree on wins.
    # Without a detector label (a pharmacy, a staircase on an old model) SigLIP 2 is the witness.
    seen = 0.5 * s.object_match + 0.5 * s.semantic_rank if has_targets else s.semantic_rank
    match = max(seen, s.text_match)
    return 0.6 * match + 0.15 * s.quality + 0.25 * s.recency


def _cosine(a: list[float], b: list[float]) -> float:
    return sum(x * y for x, y in zip(a, b, strict=False))


def pick_diverse(
    ranked: list[RankedFrame], vectors: dict[uuid.UUID, list[float]], k: int = TOP_K
) -> list[RankedFrame]:
    """The k best frames, skipping any that shows the same scene as one already picked.

    Falls back to the plain top k when there are not enough different scenes.
    """
    chosen: list[RankedFrame] = []
    for candidate in ranked[:DIVERSE_POOL]:
        if len(chosen) == k:
            break
        vec = vectors.get(candidate.frame.id)
        same = False
        for picked in chosen:
            other = vectors.get(picked.frame.id)
            if vec is not None and other is not None:
                same = _cosine(vec, other) >= SAME_SCENE_COSINE
            else:
                gap = abs((candidate.frame.captured_at - picked.frame.captured_at).total_seconds())
                same = gap < SAME_SCENE_SECONDS
            if same:
                break
        if not same:
            chosen.append(candidate)
    for candidate in ranked:  # not enough different scenes: fill up with the next best frames
        if len(chosen) == k:
            break
        if candidate not in chosen:
            chosen.append(candidate)
    return sorted(chosen, key=lambda r: r.rank, reverse=True)


class FrameSearch(Protocol):
    """What the ask pipeline needs: Retriever (models) or timepick.TimeRetriever (cloud mode)."""

    async def search(
        self, analysis: QuestionAnalysis, window: TimeWindow, user_id: uuid.UUID
    ) -> SearchResult: ...


class Retriever:
    def __init__(self, db: Database, vectors: VectorStore | None, embedder: TextEmbedder | None) -> None:
        self.db = db
        self.vectors = vectors
        self.embedder = embedder

    async def search(
        self, analysis: QuestionAnalysis, window: TimeWindow, user_id: uuid.UUID
    ) -> SearchResult:
        """The best frames of `user_id`'s camera for this question, inside `window`."""
        timings: dict[str, float] = {}

        # 1. PostgreSQL: frames in the window + OCR full-text and trigram scores
        t0 = time.perf_counter()
        keywords = analysis.keywords
        fts_query = " OR ".join(keywords)
        async with self.db.session() as session:
            rows = (
                (
                    await session.execute(
                        _FRAMES_SQL,
                        {
                            "q": fts_query,
                            "kws": keywords,
                            "user_id": user_id,
                            "since": window.since,
                            "until": window.until,
                            "limit": MAX_CANDIDATES,
                        },
                    )
                )
                .mappings()
                .all()
            )
        timings["db"] = (time.perf_counter() - t0) * 1000

        # 2. Qdrant: meaning match between the question and every frame in the window
        semantic: dict[uuid.UUID, float] = {}
        semantic_rank: dict[uuid.UUID, float] = {}
        if analysis.query_text and rows and self.vectors is not None and self.embedder is not None:
            t1 = time.perf_counter()
            try:
                vector = self.embedder.embed_text(analysis.query_text)
                timings["embed"] = (time.perf_counter() - t1) * 1000
                t2 = time.perf_counter()
                hits = await self.vectors.search(vector, user_id, window.since, window.until, limit=50)
                timings["vector"] = (time.perf_counter() - t2) * 1000
                semantic = {h.frame_id: self.embedder.match_probability(h.cosine) for h in hits}
                if semantic and (best_p := max(semantic.values())) > 0:
                    semantic_rank = {fid: p / best_p for fid, p in semantic.items()}
            except Exception:
                log.exception("search.vector_failed")

        # 3. Combine everything per frame
        targets = set(analysis.targets)
        needs_subject = analysis.intent == "read" and bool(analysis.subject_words)
        ranked: list[RankedFrame] = []
        for row in rows:
            frame = FrameRecord(
                id=row["id"],
                captured_at=row["captured_at"],
                image_key=row["image_key"],
                width=row["width"],
                height=row["height"],
                ocr_text=row["ocr_text"] or "",
                ocr_confidence=row["ocr_confidence"],
                ocr_lines=row["ocr_lines"] or [],
                objects=row["objects"] or [],
                sharpness=row["sharpness"],
                brightness=row["brightness"],
                informativeness=row["informativeness"],
                ready=row["ready_at"] is not None,
            )
            fts = float(row["fts"] or 0.0)
            trgm = float(row["trgm"] or 0.0)
            text_match = 1.0 if fts > 0 else (trgm if trgm >= 0.45 else 0.0)
            object_match = max(
                (float(o["confidence"]) for o in frame.objects if o.get("label") in targets), default=0.0
            )
            signals = FrameSignals(
                semantic=semantic.get(frame.id, 0.0),
                text_match=text_match,
                object_match=object_match,
                has_text=bool(frame.ocr_text.strip()),
                ocr_confidence=float(frame.ocr_confidence or 0.0),
                text_quality=text_quality(frame.ocr_text, frame.ocr_confidence),
                quality=frame_quality(frame.sharpness, frame.brightness),
                recency=recency_score(frame.captured_at, window),
                semantic_rank=semantic_rank.get(frame.id, 0.0),
                text_prominence=text_prominence(frame.ocr_lines),
            )
            rank = rank_frame(analysis.intent, signals, needs_subject, bool(targets))
            ranked.append(RankedFrame(frame, signals, rank))

        ranked.sort(key=lambda r: r.rank, reverse=True)
        top = ranked[:TOP_K]
        if analysis.intent in ("read", "find") and len(ranked) > TOP_K:
            vectors: dict[uuid.UUID, list[float]] = {}
            if self.vectors is not None:
                try:
                    vectors = await self.vectors.get_vectors([r.frame.id for r in ranked[:DIVERSE_POOL]])
                except Exception:
                    log.exception("search.vectors_failed")
            top = pick_diverse(ranked, vectors)
        timings["search"] = (time.perf_counter() - t0) * 1000
        return SearchResult(top, len(rows), timings)
