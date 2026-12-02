"""Server-side face blur: a second guard after the phone's own blur (hard rule 4).

Uses the YuNet face DETECTOR (boxes only). There is no face recognition anywhere in
Blinder: we never compute face embeddings or compare faces, we only hide them.

YuNet also finds some animal faces (a dog looking at the camera scores ~0.84), and blurring
them hid the only dog of a walk ("did I pass a dog?" in tests/report/results.md). So when YuNet
finds a face, the small COCO YOLO of the objects worker looks at the frame once: a face that
lies mostly inside a clear dog or cat box, and touches no person box, is left alone. Every
other face is blurred, and so is every face when that check cannot run (fail closed).
"""

from __future__ import annotations

import threading
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path
from typing import TYPE_CHECKING, Any

import cv2

from blinder.logs import get_logger
from blinder.vision.quality import Image

if TYPE_CHECKING:
    from blinder.config import Settings

log = get_logger(__name__)

YUNET_PATH = Path(__file__).resolve().parents[1] / "assets" / "face_detection_yunet_2023mar.onnx"
DETECT_WIDTH = 640

XYXY = tuple[float, float, float, float]  # pixels: x1, y1, x2, y2

ANIMALS = frozenset({"dog", "cat"})
ANIMAL_MIN_SCORE = 0.5  # only a clear dog or cat leaves a face alone
PERSON_MIN_SCORE = 0.15  # any hint of a person keeps the blur
MOSTLY_INSIDE = 0.6  # share of the face box inside the animal's box
TOUCHES_PERSON = 0.2  # share of the face box inside a person's box that keeps the blur


@dataclass(frozen=True)
class Surroundings:
    """What the animal check saw: clear dog/cat boxes and every likely person box."""

    animals: list[XYXY] = field(default_factory=list)
    people: list[XYXY] = field(default_factory=list)


def _share_inside(face: XYXY, box: XYXY) -> float:
    """How much of the face box lies inside `box` (0..1)."""
    ix = max(0.0, min(face[2], box[2]) - max(face[0], box[0]))
    iy = max(0.0, min(face[3], box[3]) - max(face[1], box[1]))
    area = max(1e-6, (face[2] - face[0]) * (face[3] - face[1]))
    return ix * iy / area


def is_animal_face(face: tuple[int, int, int, int], around: Surroundings) -> bool:
    """`face` is YuNet's (x, y, w, h). True only when it lies mostly inside a dog or cat box and
    touches no person box: a person holding a dog, or a face the YOLO missed, stays blurred."""
    x, y, w, h = face
    box = (float(x), float(y), float(x + w), float(y + h))
    if any(_share_inside(box, person) >= TOUCHES_PERSON for person in around.people):
        return False
    return any(_share_inside(box, animal) >= MOSTLY_INSIDE for animal in around.animals)


class AnimalCheck:
    """Dog, cat and person boxes from the objects worker's general COCO YOLO (yolo11n by
    default, ~20 ms on a Mac CPU, ~5-9 ms on its GPU), loaded the first time a face is found.
    Thread-safe: the ingest blurs in worker threads."""

    def __init__(self, weights: Callable[[], Path], device: str = "auto") -> None:
        self._weights = weights
        self._device = device
        self._model: Any = None
        self._failed: str | None = None
        self._lock = threading.Lock()

    def _load(self) -> Any:
        if self._failed is not None:
            raise RuntimeError(self._failed)
        try:
            from ultralytics import YOLO

            from blinder.vision.device import pick_device

            self._device = pick_device(self._device)
            self._model = YOLO(str(self._weights()))
            log.info("faces.animal_check_ready", device=self._device)
        except Exception as exc:  # no vision extra, no weights: blur every face, say so once
            self._failed = f"animal check unavailable: {exc}"
            log.warning("faces.animal_check_unavailable", error=str(exc)[:200])
            raise
        return self._model

    def find(self, bgr: Image) -> Surroundings:
        with self._lock:
            model = self._model or self._load()
            result = model.predict(bgr, conf=PERSON_MIN_SCORE, device=self._device, verbose=False, imgsz=640)[
                0
            ]
        around = Surroundings()
        names = result.names
        for box, score, cls in zip(
            result.boxes.xyxy.cpu().numpy(),
            result.boxes.conf.cpu().numpy(),
            result.boxes.cls.cpu().numpy(),
            strict=True,
        ):
            label = str(names[int(cls)]).lower()
            xyxy = (float(box[0]), float(box[1]), float(box[2]), float(box[3]))
            if label == "person":
                around.people.append(xyxy)
            elif label in ANIMALS and float(score) >= ANIMAL_MIN_SCORE:
                around.animals.append(xyxy)
        return around


class FaceBlurrer:
    def __init__(
        self, model_path: Path = YUNET_PATH, score_threshold: float = 0.6, animals: AnimalCheck | None = None
    ) -> None:
        self._detector = cv2.FaceDetectorYN.create(
            str(model_path), "", (320, 320), score_threshold, 0.3, 5000
        )
        # One guard is shared by threads (the ingest's worker threads, the API's danger-alert
        # snapshots): YuNet's setInputSize + detect must run as one step, never interleaved.
        self._detect_lock = threading.Lock()
        self.animals = animals

    @classmethod
    def for_server(cls, settings: Settings) -> FaceBlurrer:
        """The guard the ingest and the API use: YuNet plus the animal check (FACE_GUARD_ANIMALS)."""
        animals = None
        if settings.face_guard_animals:
            from blinder.vision.yolo import ensure_weights

            animals = AnimalCheck(
                lambda: ensure_weights(settings.yolo_model, settings.models_dir / "yolo"),
                settings.yolo_device,
            )
        return cls(animals=animals)

    def detect(self, bgr: Image) -> list[tuple[int, int, int, int]]:
        """Face boxes (x, y, w, h) in full-image pixels."""
        h, w = bgr.shape[:2]
        scale = min(1.0, DETECT_WIDTH / w)
        small = cv2.resize(bgr, (round(w * scale), round(h * scale))) if scale < 1.0 else bgr
        with self._detect_lock:
            self._detector.setInputSize((small.shape[1], small.shape[0]))
            _, faces = self._detector.detect(small)
        if faces is None:
            return []
        boxes = []
        for face in faces:
            x, y, bw, bh = (float(v) / scale for v in face[:4])
            boxes.append((int(x), int(y), int(bw), int(bh)))
        return boxes

    def faces_to_blur(self, bgr: Image) -> list[tuple[int, int, int, int]]:
        """YuNet's faces minus the ones that are clearly a dog's or a cat's (see the module doc)."""
        boxes = self.detect(bgr)
        if not boxes or self.animals is None:
            return boxes
        try:
            around = self.animals.find(bgr)
        except Exception:
            return boxes  # fail closed: the check could not run, so every face is hidden
        kept = [box for box in boxes if not is_animal_face(box, around)]
        if len(kept) < len(boxes):
            log.info("faces.animal_faces_left", animal_faces=len(boxes) - len(kept), blurred=len(kept))
        return kept

    def blur(self, bgr: Image) -> tuple[Image, int]:
        """Return a copy with every detected face hidden, and how many there were.

        Each face (plus 30% around it, for hair/ears/chin) is averaged down to 6x6 blocks and
        then blurred with a kernel half the region's size: no eyes, mouth or outline survive,
        and the face detector itself can no longer find a face there (tested in test_models.py).
        """
        boxes = self.faces_to_blur(bgr)
        if not boxes:
            return bgr, 0
        out = bgr.copy()
        h, w = out.shape[:2]
        for x, y, bw, bh in boxes:
            pad_x, pad_y = int(bw * 0.3), int(bh * 0.3)
            x1, y1 = max(0, x - pad_x), max(0, y - pad_y)
            x2, y2 = min(w, x + bw + pad_x), min(h, y + bh + pad_y)
            if x2 <= x1 or y2 <= y1:
                continue
            region = out[y1:y2, x1:x2]
            # INTER_AREA averages every pixel (INTER_LINEAR would sample a few and keep features)
            tiny = cv2.resize(region, (6, 6), interpolation=cv2.INTER_AREA)
            blocks = cv2.resize(tiny, (x2 - x1, y2 - y1), interpolation=cv2.INTER_NEAREST)
            k = max(3, (min(x2 - x1, y2 - y1) // 2) | 1)  # odd kernel, half the region
            out[y1:y2, x1:x2] = cv2.GaussianBlur(blocks, (k, k), 0)
        return out, len(boxes)
