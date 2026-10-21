"""OpenCV frame measurements, the final frame pick, dark-frame fixing and the face guard."""

from __future__ import annotations

import itertools
from datetime import UTC, datetime, timedelta

import cv2
import numpy as np
import pytest

from blinder.vision.enhance import enhance_dark, needs_enhancement
from blinder.vision.picker import FramePicker, PickerConfig
from blinder.vision.quality import analyze, novelty

T0 = datetime(2026, 10, 21, 12, 0, 0, tzinfo=UTC)


def scene(seed: int = 0, brightness: int = 128, w: int = 1280, h: int = 720) -> np.ndarray:
    """A detailed synthetic 'street': random rectangles and text."""
    rng = np.random.default_rng(seed)
    img = np.full((h, w, 3), brightness, dtype=np.uint8)
    for _ in range(40):
        x, y = int(rng.integers(0, w - 100)), int(rng.integers(0, h - 100))
        color = tuple(int(c) for c in rng.integers(0, 255, 3))
        cv2.rectangle(
            img, (x, y), (x + int(rng.integers(20, 200)), y + int(rng.integers(20, 200))), color, -1
        )
    cv2.putText(img, f"EXIT {seed}", (100, 300), cv2.FONT_HERSHEY_SIMPLEX, 3, (255, 255, 255), 6)
    return img


def blurred(img: np.ndarray) -> np.ndarray:
    return cv2.GaussianBlur(img, (41, 41), 15)


def test_sharp_beats_blurred() -> None:
    sharp, soft = analyze(scene()), analyze(blurred(scene()))
    assert sharp.sharpness > 5 * soft.sharpness
    assert sharp.informativeness > soft.informativeness


def test_brightness_is_0_to_1() -> None:
    assert analyze(np.zeros((100, 100, 3), np.uint8)).brightness == 0.0
    assert analyze(np.full((100, 100, 3), 255, np.uint8)).brightness == 1.0


def test_novelty_ignores_exposure_changes() -> None:
    a = analyze(scene(1))
    brighter = analyze(cv2.convertScaleAbs(scene(1), alpha=1.0, beta=30))
    other = analyze(scene(2))
    assert novelty(brighter.thumb, a.thumb) < novelty(other.thumb, a.thumb)


def test_picker_keeps_at_most_one_frame_per_second() -> None:
    picker = FramePicker(PickerConfig(max_kept_fps=1.0))
    kept = []
    for i in range(50):  # 10 seconds at 5 fps, always a new scene
        k, _ = picker.offer(scene(i), T0 + timedelta(seconds=i * 0.2))
        if k:
            kept.append(k)
    assert 8 <= len(kept) <= 10
    gaps = [(b.captured_at - a.captured_at).total_seconds() for a, b in itertools.pairwise(kept)]
    assert min(gaps) >= 0.5


def test_picker_rejects_blur_dark_and_repeats_but_keeps_a_heartbeat() -> None:
    picker = FramePicker(PickerConfig(max_kept_fps=1.0, heartbeat_seconds=5.0))
    assert picker.offer(blurred(scene()), T0)[1] == "blurry"
    assert picker.offer(np.zeros((720, 1280, 3), np.uint8), T0)[1] == "dark"
    picker.offer(scene(7), T0)
    first, _ = picker.offer(scene(7), T0 + timedelta(seconds=1.1))  # closes the first slot
    assert first is not None
    assert picker.offer(scene(7), T0 + timedelta(seconds=2))[1] == "repeat"
    # standing still: after the heartbeat period the same view is kept again
    picker.offer(scene(7), T0 + timedelta(seconds=6.2))
    again, _ = picker.offer(scene(7), T0 + timedelta(seconds=7.5))
    assert again is not None


def test_picker_slot_winner_is_the_best_frame() -> None:
    picker = FramePicker(PickerConfig(max_kept_fps=1.0))
    picker.offer(cv2.GaussianBlur(scene(3), (5, 5), 1.5), T0)  # acceptable but softer
    picker.offer(scene(3), T0 + timedelta(seconds=0.4))  # sharper: should win the slot
    winner = picker.flush(T0 + timedelta(seconds=1.2))
    assert winner is not None and winner.captured_at == T0 + timedelta(seconds=0.4)


def test_dark_frames_are_brightened() -> None:
    dark = scene(brightness=25) // 4
    before = analyze(dark).brightness
    assert needs_enhancement(before)
    after = analyze(enhance_dark(dark)).brightness
    assert after > before + 0.1


def test_face_guard_blurs_only_the_face_region(monkeypatch: pytest.MonkeyPatch) -> None:
    from blinder.vision.faces import FaceBlurrer

    guard = FaceBlurrer()
    img = scene(4)
    monkeypatch.setattr(guard, "detect", lambda _img: [(400, 200, 120, 160)])
    out, count = guard.blur(img)
    assert count == 1
    assert not np.array_equal(out[200:360, 400:520], img[200:360, 400:520])
    assert np.array_equal(out[600:700, 0:100], img[600:700, 0:100])


def test_face_detector_finds_nothing_in_an_empty_scene() -> None:
    from blinder.vision.faces import FaceBlurrer

    assert FaceBlurrer().detect(scene(5)) == []
