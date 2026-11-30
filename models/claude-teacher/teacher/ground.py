"""B. GROUND: one box per Claude name with Ultralytics YOLOE text prompts.

Confidence floor (default 0.05) - why so low:
YOLOE's text-prompt scores run far lower than a closed-set detector's, and every box we keep is
checked by Claude in step C anyway, so grounding should favour recall. Measured on the 3-photo
pilot (Claude Opus 5.5 names): above 0.15 YOLOE found 12 boxes; between 0.05 and 0.15 it added 7
more, about half of them right (the second handrail, the metal roof, ...) and the rest the kind
Claude rejects or renames. Below 0.05 it is mostly fragments and duplicates. Each extra crop costs
~$0.001 to verify on Opus (~$0.00003 on Haiku), far less than a missed label. A per-name cap (5),
a per-image cap (30) and same-name duplicate removal bound the verify cost on cluttered scenes;
boxes under 12 px on their short side are dropped (Claude cannot judge them, and they would be
useless labels at 640 px).
"""

from __future__ import annotations

import contextlib
import os
import threading
from collections.abc import Iterator
from dataclasses import dataclass
from pathlib import Path
from typing import Any

DEFAULT_CONF = 0.05
MAX_PER_NAME = 5
MAX_PER_IMAGE = 30
MIN_SIDE_PX = 12


@dataclass
class Box:
    name: str
    conf: float
    xyxy: tuple[float, float, float, float]

    def area(self) -> float:
        x1, y1, x2, y2 = self.xyxy
        return max(0.0, x2 - x1) * max(0.0, y2 - y1)


def iou(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> float:
    ix1, iy1 = max(a[0], b[0]), max(a[1], b[1])
    ix2, iy2 = min(a[2], b[2]), min(a[3], b[3])
    inter = max(0.0, ix2 - ix1) * max(0.0, iy2 - iy1)
    union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - inter
    return inter / union if union > 0 else 0.0


def overlap_of_smaller(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> float:
    ix1, iy1 = max(a[0], b[0]), max(a[1], b[1])
    ix2, iy2 = min(a[2], b[2]), min(a[3], b[3])
    inter = max(0.0, ix2 - ix1) * max(0.0, iy2 - iy1)
    smaller = min((a[2] - a[0]) * (a[3] - a[1]), (b[2] - b[0]) * (b[3] - b[1]))
    return inter / smaller if smaller > 0 else 0.0


def same_object(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> bool:
    """Two same-name boxes on one object: heavy overlap, or one (almost) inside the other."""
    return iou(a, b) >= 0.5 or overlap_of_smaller(a, b) >= 0.85


def postprocess(
    raw: list[tuple[int, float, tuple[float, float, float, float]]],
    names: list[str],
    image_size: tuple[int, int],
    *,
    conf: float = DEFAULT_CONF,
    max_per_name: int = MAX_PER_NAME,
    max_per_image: int = MAX_PER_IMAGE,
    min_side_px: float = MIN_SIDE_PX,
) -> list[Box]:
    """(class index, score, xyxy) from YOLOE -> clipped, filtered, capped Boxes (best first)."""
    w, h = image_size
    boxes: list[Box] = []
    for cls_idx, score, (x1, y1, x2, y2) in raw:
        if score < conf or not 0 <= cls_idx < len(names):
            continue
        x1, x2 = max(0.0, min(x1, w)), max(0.0, min(x2, w))
        y1, y2 = max(0.0, min(y1, h)), max(0.0, min(y2, h))
        if min(x2 - x1, y2 - y1) < min_side_px:
            continue
        boxes.append(Box(names[cls_idx], float(score), (x1, y1, x2, y2)))
    boxes.sort(key=lambda b: b.conf, reverse=True)
    per_name: dict[str, int] = {}
    kept: list[Box] = []
    for b in boxes:
        if per_name.get(b.name, 0) >= max_per_name:
            continue
        if any(k.name == b.name and same_object(k.xyxy, b.xyxy) for k in kept):
            continue
        per_name[b.name] = per_name.get(b.name, 0) + 1
        kept.append(b)
        if len(kept) >= max_per_image:
            break
    return kept


class Grounder:
    """YOLOE with per-image text prompts. Thread-safe (one predict at a time); text embeddings cached per name."""

    def __init__(self, weights: Path, *, conf: float = DEFAULT_CONF, device: str | None = None, imgsz: int = 640) -> None:
        from ultralytics import YOLOE

        self.model = YOLOE(str(weights))
        self.weights_dir = Path(weights).resolve().parent
        self.conf = conf
        self.imgsz = imgsz
        self.device = device or _pick_device()
        self._pe: dict[str, Any] = {}
        self._lock = threading.Lock()
        # Ultralytics looks for the MobileCLIP text encoder (mobileclip_blt.ts, 600 MB) in the cwd and
        # downloads it there if missing, and by default reloads it on every get_text_pe call. Load it
        # once here, from the shared copy in weights/yolo/clip/ (or weights/yolo/), and keep it cached
        # on the model: later calls never touch the cwd (other threads rely on it staying put).
        with _cwd(self._text_encoder_dir()):
            self.model.model.get_text_pe(["object"], cache_clip_model=True)

    def _text_encoder_dir(self) -> Path:
        for d in (self.weights_dir / "clip", self.weights_dir):
            if (d / "mobileclip_blt.ts").is_file():
                return d
        return self.weights_dir

    def _text_pe(self, names: list[str]) -> Any:
        import torch

        missing = [n for n in names if n not in self._pe]
        if missing:
            pe = self.model.model.get_text_pe(missing, cache_clip_model=True)  # (1, len(missing), D)
            for i, n in enumerate(missing):
                self._pe[n] = pe[:, i : i + 1].detach().cpu()
        return torch.cat([self._pe[n] for n in names], dim=1)

    def ground(self, image: Any, names: list[str]) -> list[Box]:
        if not names:
            return []
        with self._lock:
            self.model.set_classes(names, self._text_pe(names))
            # Predict at a low floor; postprocess applies the real threshold (keeps it testable).
            result = self.model.predict(
                image, conf=min(self.conf, 0.05), iou=0.5, imgsz=self.imgsz, device=self.device, verbose=False
            )[0]
        raw: list[tuple[int, float, tuple[float, float, float, float]]] = []
        if result.boxes is not None and len(result.boxes):
            for cls_idx, score, xyxy in zip(
                result.boxes.cls.tolist(), result.boxes.conf.tolist(), result.boxes.xyxy.tolist(), strict=True
            ):
                raw.append((int(cls_idx), float(score), tuple(xyxy)))  # type: ignore[arg-type]
        return postprocess(raw, names, image.size, conf=self.conf)


@contextlib.contextmanager
def _cwd(path: Path) -> Iterator[None]:
    old = os.getcwd()
    os.chdir(path)
    try:
        yield
    finally:
        os.chdir(old)


def _pick_device() -> str:
    try:
        import torch

        if torch.backends.mps.is_available():
            return "mps"
        if torch.cuda.is_available():
            return "0"
    except Exception:  # noqa: BLE001
        pass
    return "cpu"
