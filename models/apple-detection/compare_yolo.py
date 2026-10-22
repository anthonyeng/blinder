"""Is Apple's 8-bit YOLOv3 (62 MB) as good as the 16-bit one (124 MB)? Compare them on real photos.

    uv run python fetch_models.py --fp16 && uv run python compare_yolo.py   # -> export/yolo_int8_vs_fp16.json

On the held-out Open Images photos of models/door-yolo, both models run at the phone's settings
(confidence >= 0.4, IoU 0.45). A detection "agrees" when the other model has the same label with
box IoU >= 0.5. The app ships Int8 unless it clearly loses detections.
"""

from __future__ import annotations

import json
from pathlib import Path

import coremltools as ct
import numpy as np
from PIL import Image

HERE = Path(__file__).resolve().parent
PHOTOS = sorted((HERE.parent / "door-yolo" / "data" / "images" / "val").glob("*.jpg"))[:120]
OUT = HERE / "export" / "yolo_int8_vs_fp16.json"
CONFIDENCE, IOU = 0.4, 0.45


def labels(model: ct.models.MLModel) -> list[str]:
    for sub in model.get_spec().pipeline.models:
        if sub.WhichOneof("Type") == "nonMaximumSuppression":
            return list(sub.nonMaximumSuppression.stringClassLabels.vector)
    raise SystemExit("no NMS layer")


def detect(model: ct.models.MLModel, names: list[str], image: Image.Image) -> list[tuple[str, float, np.ndarray]]:
    out = model.predict({"image": image.resize((416, 416)), "iouThreshold": IOU, "confidenceThreshold": CONFIDENCE})
    conf, coords = np.asarray(out["confidence"]), np.asarray(out["coordinates"])
    found = []
    for row, (cx, cy, w, h) in zip(conf, coords, strict=True):
        k = int(np.argmax(row))
        found.append((names[k], float(row[k]), np.array([cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2])))
    return found


def iou(a: np.ndarray, b: np.ndarray) -> float:
    w = max(0.0, min(a[2], b[2]) - max(a[0], b[0]))
    h = max(0.0, min(a[3], b[3]) - max(a[1], b[1]))
    inter = w * h
    union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - inter
    return inter / union if union > 0 else 0.0


def agree(mine: list, theirs: list) -> int:
    return sum(1 for name, _, box in mine if any(n == name and iou(box, b) >= 0.5 for n, _, b in theirs))


def main() -> None:
    int8 = ct.models.MLModel(str(HERE / "weights" / "YOLOv3Int8LUT.mlmodel"))
    fp16 = ct.models.MLModel(str(HERE / "weights" / "YOLOv3FP16.mlmodel"))
    names = labels(int8)
    totals = {"photos": 0, "int8": 0, "fp16": 0, "int8_found_by_fp16": 0, "fp16_found_by_int8": 0}
    for photo in PHOTOS:
        image = Image.open(photo).convert("RGB")
        a, b = detect(int8, names, image), detect(fp16, names, image)
        totals["photos"] += 1
        totals["int8"] += len(a)
        totals["fp16"] += len(b)
        totals["int8_found_by_fp16"] += agree(a, b)
        totals["fp16_found_by_int8"] += agree(b, a)
    totals["fp16_detections_kept_by_int8"] = round(totals["fp16_found_by_int8"] / max(1, totals["fp16"]), 3)
    totals["int8_detections_confirmed_by_fp16"] = round(totals["int8_found_by_fp16"] / max(1, totals["int8"]), 3)
    OUT.write_text(json.dumps(totals, indent=2) + "\n")
    print(json.dumps(totals, indent=2))


if __name__ == "__main__":
    main()
