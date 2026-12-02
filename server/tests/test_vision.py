"""OpenCV frame measurements, the final frame pick, dark-frame fixing and the face guard."""

from __future__ import annotations

import contextlib
import itertools
import threading
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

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


# ---------------------------------------------------------------------- face guard vs animal faces
DOG_FRAME = Path(__file__).parent / "assets" / "proxy-08-ar-dog.jpg"
# proxy-08-ar, t = 31 s: the dog of "هل مررت بجانب كلب سابقًا؟" (Open Images V7 validation, CC BY 2.0).
# YOLO11n's dog box on it (tests/test_models.py checks the real model gives the same).
DOG_BOX = (137.0, 74.0, 815.0, 663.0)


class _FakeCheck:
    def __init__(self, around: Any = None, fail: bool = False) -> None:
        self.around, self.fail, self.calls = around, fail, 0

    def find(self, _bgr: Any) -> Any:
        self.calls += 1
        if self.fail:
            raise RuntimeError("YOLO unavailable")
        return self.around


def test_yunet_takes_the_test_set_dog_for_a_face() -> None:
    from blinder.vision.faces import FaceBlurrer

    assert len(FaceBlurrer().detect(cv2.imread(str(DOG_FRAME)))) == 1  # the miss in results.md


def test_a_dogs_face_is_left_alone_and_every_human_face_is_still_blurred() -> None:
    from blinder.vision.faces import FaceBlurrer, Surroundings

    dog = cv2.imread(str(DOG_FRAME))
    guard = FaceBlurrer(animals=_FakeCheck(Surroundings(animals=[DOG_BOX])))  # type: ignore[arg-type]
    out, count = guard.blur(dog)
    assert count == 0 and np.array_equal(out, dog)

    # A person next to (or holding) the dog: the face stays blurred.
    person = (300.0, 0.0, 700.0, 720.0)
    guard.animals = _FakeCheck(Surroundings(animals=[DOG_BOX], people=[person]))  # type: ignore[assignment]
    assert guard.blur(dog)[1] == 1
    # The check failed (no YOLO, no weights): fail closed.
    guard.animals = _FakeCheck(fail=True)  # type: ignore[assignment]
    assert guard.blur(dog)[1] == 1
    # No dog or cat seen: a face is a face.
    guard.animals = _FakeCheck(Surroundings())  # type: ignore[assignment]
    assert guard.blur(dog)[1] == 1
    # No face found: the animal check does not even run (it costs ~20 ms).
    check = _FakeCheck(Surroundings(animals=[DOG_BOX]))
    guard.animals = check  # type: ignore[assignment]
    assert guard.blur(scene(5))[1] == 0 and check.calls == 0


def test_only_a_face_mostly_inside_the_animal_counts() -> None:
    from blinder.vision.faces import Surroundings, is_animal_face

    dog = Surroundings(animals=[(100.0, 100.0, 300.0, 300.0)])
    assert is_animal_face((120, 120, 100, 100), dog)  # all inside
    assert not is_animal_face((250, 250, 100, 100), dog)  # a quarter inside: a person by the dog
    with_person = Surroundings(animals=dog.animals, people=[(190.0, 0.0, 400.0, 400.0)])
    assert not is_animal_face((120, 120, 100, 100), with_person)  # touches a person box


# ---------------------------------------------------------------------- face guard across threads
class _SizeCheckingDetector:
    """Stands in for cv2.FaceDetectorYN: like YuNet, detect() fails when the image is not the size
    set by setInputSize(). Two callers that interleave (setInputSize, setInputSize, detect) break
    it; the barrier makes the interleaving happen whenever nothing serialises the pair."""

    def __init__(self) -> None:
        self.size: tuple[int, int] | None = None
        self.barrier = threading.Barrier(2)

    def setInputSize(self, size: tuple[int, int]) -> None:  # OpenCV's name
        self.size = size
        with contextlib.suppress(threading.BrokenBarrierError):
            self.barrier.wait(timeout=0.3)

    def detect(self, image: np.ndarray) -> tuple[int, None]:
        if self.size != (image.shape[1], image.shape[0]):
            raise cv2.error("Size does not match. Call setInputSize(size) if input size does not match")
        return 1, None


def test_the_face_guard_is_safe_to_share_between_threads() -> None:
    """The API's guard is shared by the HTTP ingest (worker threads) and the danger-alert
    snapshots (asyncio.to_thread): YuNet's setInputSize + detect must not interleave."""
    from concurrent.futures import ThreadPoolExecutor

    from blinder.vision.faces import FaceBlurrer

    guard = FaceBlurrer()
    guard._detector = _SizeCheckingDetector()  # type: ignore[assignment]
    small, large = scene(1, w=320, h=240), scene(2, w=640, h=480)
    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(guard.detect, [small, large]))
    assert results == [[], []]
