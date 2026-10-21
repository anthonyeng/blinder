"""Object detection with Ultralytics YOLO.

Two models run on every kept frame:
  - a general COCO model (people, cars, chairs, ...), and
  - our door detector fine-tuned on Open Images "Door" (models/door-yolo), when present.
On an NVIDIA GPU with YOLO_TENSORRT=true the models are exported once to TensorRT
engines (FP16) and loaded from those; otherwise PyTorch runs on MPS or CPU.
"""

from __future__ import annotations

from pathlib import Path
from typing import Any

import numpy as np
import numpy.typing as npt

from blinder.logs import get_logger
from blinder.vision.device import pick_device

log = get_logger(__name__)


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
    ) -> None:
        self.device = pick_device(device)
        self.min_confidence = min_confidence
        self.models = [_load(general_weights, self.device, tensorrt)]
        if door_weights is not None and door_weights.exists():
            self.models.append(_load(door_weights, self.device, tensorrt))
        else:
            log.warning("yolo.no_door_model", path=str(door_weights))

    def detect(self, bgr: npt.NDArray[np.uint8]) -> list[dict[str, Any]]:
        found: list[dict[str, Any]] = []
        for model in self.models:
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
                found.append(
                    {
                        "label": str(names[int(cls)]).lower(),
                        "confidence": round(float(conf), 3),
                        "box": [round(float(v), 4) for v in box],
                    }
                )
        found.sort(key=lambda o: -o["confidence"])
        return found[:30]
