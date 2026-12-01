"""Object detection with Ultralytics YOLO.

Up to three models run on every kept frame:
  - a general COCO model (people, cars, chairs, ...),
  - our door detector fine-tuned on Open Images "Door" (models/door-yolo), when present, and
  - the Open Images "Everyday" detector (80 classes: stairs, doors, benches, traffic signs,
    cabinets ...; models/everyday), when present. Its labels are stored under the COCO name
    when COCO has the same thing ("table" -> "dining table"), so the search and Claude see one
    name per thing, and a box both models found is kept once.
On an NVIDIA GPU with YOLO_TENSORRT=true the models are exported once to TensorRT
engines (FP16) and loaded from those; otherwise PyTorch runs on MPS or CPU.
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import numpy as np
import numpy.typing as npt

from blinder.config import REPO_ROOT, SHARED_DIR
from blinder.logs import get_logger
from blinder.vision.device import pick_device

log = get_logger(__name__)

EVERYDAY_LABELS = REPO_ROOT / "models" / "apple-detection" / "export" / "everyday_labels.json"
SAME_BOX_IOU = 0.6  # two models' boxes of the same label overlapping this much are one object


def everyday_to_coco() -> dict[str, str]:
    """Everyday label -> COCO label, for the Everyday classes COCO also has ("television" -> "tv")."""
    if not EVERYDAY_LABELS.exists():
        return {}
    vocab_ids = json.loads(EVERYDAY_LABELS.read_text(encoding="utf-8")).get("vocab_id", {})
    items = json.loads((SHARED_DIR / "vocabulary.json").read_text(encoding="utf-8"))["items"]
    coco = {item["id"]: item["coco"] for item in items if item.get("coco")}
    return {label: coco[vid] for label, vid in vocab_ids.items() if vid in coco}


def _iou(a: list[float], b: list[float]) -> float:
    ix = max(0.0, min(a[2], b[2]) - max(a[0], b[0]))
    iy = max(0.0, min(a[3], b[3]) - max(a[1], b[1]))
    inter = ix * iy
    union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - inter
    return inter / union if union > 0 else 0.0


def merge_duplicates(found: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Keep the most confident box when several models boxed the same object with the same label."""
    kept: list[dict[str, Any]] = []
    for obj in sorted(found, key=lambda o: -o["confidence"]):
        if not any(k["label"] == obj["label"] and _iou(k["box"], obj["box"]) >= SAME_BOX_IOU for k in kept):
            kept.append(obj)
    return kept


def _load(weights: Path, device: str, tensorrt: bool) -> Any:
    from ultralytics import YOLO

    if tensorrt and device == "cuda":
        engine = weights.with_suffix(".engine")
        if not engine.exists():
            log.info("yolo.exporting_tensorrt", weights=str(weights))
            YOLO(str(weights)).export(format="engine", half=True, device=0)
        return YOLO(str(engine), task="detect")
    return YOLO(str(weights))


def ensure_weights(name: str, folder: Path) -> Path:
    """Download an official Ultralytics checkpoint (e.g. yolo11n.pt) into `folder` once."""
    from ultralytics.utils.downloads import attempt_download_asset

    folder.mkdir(parents=True, exist_ok=True)
    path = folder / name
    if not path.exists():
        attempt_download_asset(str(path))
    return path


class ObjectDetector:
    def __init__(
        self,
        general_weights: Path,
        door_weights: Path | None,
        device: str = "auto",
        tensorrt: bool = False,
        min_confidence: float = 0.35,
        everyday_weights: Path | None = None,
    ) -> None:
        self.device = pick_device(device)
        self.min_confidence = min_confidence
        # (model, label renames)
        self.models: list[tuple[Any, dict[str, str]]] = [(_load(general_weights, self.device, tensorrt), {})]
        if door_weights is not None and door_weights.exists():
            self.models.append((_load(door_weights, self.device, tensorrt), {}))
        else:
            log.warning("yolo.no_door_model", path=str(door_weights))
        if everyday_weights is not None and everyday_weights.exists():
            self.models.append((_load(everyday_weights, self.device, tensorrt), everyday_to_coco()))
        elif everyday_weights is not None:
            log.warning("yolo.no_everyday_model", path=str(everyday_weights))

    def detect(self, bgr: npt.NDArray[np.uint8]) -> list[dict[str, Any]]:
        found: list[dict[str, Any]] = []
        for model, renames in self.models:
            result = model.predict(
                bgr, conf=self.min_confidence, device=self.device, verbose=False, imgsz=640
            )[0]
            names = result.names
            for box, conf, cls in zip(
                result.boxes.xyxyn.cpu().numpy(),
                result.boxes.conf.cpu().numpy(),
                result.boxes.cls.cpu().numpy(),
                strict=True,
            ):
                label = str(names[int(cls)]).lower()
                found.append(
                    {
                        "label": renames.get(label, label),
                        "confidence": round(float(conf), 3),
                        "box": [round(float(v), 4) for v in box],
                    }
                )
        return merge_duplicates(found)[:30]
