"""Hard rule 2: the confidence score decides when to say "I'm not sure" (no Claude call)."""

from __future__ import annotations

from datetime import UTC, datetime, timedelta

from blinder.ask.confidence import FrameSignals, compute_confidence, text_quality
from blinder.ask.search import frame_quality, rank_frame, recency_score
from blinder.ask.timewords import TimeWindow

THRESHOLD = 0.45


def signals(**kw: float | bool) -> FrameSignals:
    base: dict[str, float | bool] = dict(
        semantic=0.0,
        text_match=0.0,
        object_match=0.0,
        has_text=False,
        ocr_confidence=0.0,
        text_quality=0.0,
        quality=0.8,
        recency=1.0,
    )
    base.update(kw)
    return FrameSignals(**base)  # type: ignore[arg-type]


def test_no_frames_is_zero() -> None:
    assert compute_confidence("describe", None).value == 0.0


def test_describe_fresh_sharp_frame_is_confident() -> None:
    assert compute_confidence("describe", signals(quality=0.9, recency=1.0)).value > 0.8


def test_read_without_any_text_is_not_sure() -> None:
    assert compute_confidence("read", signals(semantic=0.2)).value < THRESHOLD


def test_read_with_clear_text_is_confident_even_20s_later() -> None:
    c = compute_confidence(
        "read", signals(has_text=True, ocr_confidence=0.92, text_quality=0.92, recency=0.37)
    )
    assert c.value > THRESHOLD


def test_find_something_never_seen_is_not_sure() -> None:
    assert compute_confidence("find", signals(semantic=0.03)).value < THRESHOLD


def test_find_detected_object_is_confident() -> None:
    assert compute_confidence("find", signals(object_match=0.8, semantic=0.3)).value > THRESHOLD


def test_semantic_alone_counts_half_as_evidence() -> None:
    by_meaning = compute_confidence("find", signals(semantic=0.8))
    by_detector = compute_confidence("find", signals(object_match=0.8))
    assert by_meaning.value < by_detector.value


def test_recency_halves_every_half_life() -> None:
    now = datetime(2026, 1, 1, tzinfo=UTC)
    window = TimeWindow("just", now - timedelta(seconds=30), now, half_life=15)
    assert abs(recency_score(now, window) - 1.0) < 1e-9
    assert abs(recency_score(now - timedelta(seconds=15), window) - 0.5) < 1e-9


def test_ago_window_prefers_the_moment_asked_about() -> None:
    now = datetime(2026, 1, 1, tzinfo=UTC)
    window = TimeWindow("ago", now - timedelta(seconds=180), now - timedelta(seconds=60), half_life=60)
    at_moment = recency_score(now - timedelta(seconds=120), window)
    latest = recency_score(now - timedelta(seconds=60), window)
    assert at_moment > latest


def test_quality_penalizes_dark_frames() -> None:
    assert frame_quality(300, 0.1) < frame_quality(300, 0.5)


def test_rank_read_prefers_frames_with_text() -> None:
    with_text = rank_frame("read", signals(has_text=True, ocr_confidence=0.9, text_quality=0.9, recency=0.5))
    without = rank_frame("read", signals(recency=1.0))
    assert with_text > without


def test_text_quality_prefers_real_words_over_ocr_fragments() -> None:
    assert text_quality("PHARMACY", 0.95) == 0.95
    assert text_quality("صيدلية", 0.9) == 0.9  # Arabic letters count too
    assert text_quality("K / N / C / A", 0.9) == 0.0  # fragments from a busy texture
    assert text_quality("1 / 2", 0.99) == 0.0
    assert 0 < text_quality("EXIT", 0.9) < 0.9  # a short word: some, not full, strength
    assert text_quality("", None) == 0.0


def test_garbage_ocr_does_not_make_a_read_question_confident() -> None:
    junk = signals(has_text=True, ocr_confidence=0.9, text_quality=0.0, recency=1.0)
    real = signals(has_text=True, ocr_confidence=0.9, text_quality=0.9, recency=0.5)
    assert compute_confidence("read", junk).value < THRESHOLD
    assert compute_confidence("read", real).value > THRESHOLD
    assert rank_frame("read", real) > rank_frame("read", junk)
