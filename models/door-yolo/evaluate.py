"""Evaluate the fine-tuned door detector on the held-out val split and write export/metrics.json.

    uv run python evaluate.py

Reports precision, recall, mAP50 and mAP50-95 (Ultralytics validator, IoU 0.7 NMS), precision and
recall at the confidence the iPhone app uses (0.5), and latency on this Mac:
PyTorch on the GPU (MPS) and, when export/DoorYOLO.mlpackage exists, Core ML with all compute
units (CPU + GPU + Neural Engine). iPhone latency is not measured here.
"""

from __future__ import annotations

import json
import platform
import statistics
import time
from datetime import UTC, datetime
from pathlib import Path

import numpy as np
import torch
import ultralytics
from ultralytics import YOLO

HERE = Path(__file__).resolve().parent
DATA = HERE / "data"
EXPORT = HERE / "export"
RUNS = HERE / "runs"
APP_CONFIDENCE = 0.5  # DoorDetector on the phone ignores detections below this


def at_confidence(px: np.ndarray, curve: np.ndarray, conf: float) -> float:
    """Value of a per-confidence curve (Ultralytics samples confidence 0..1 in 1000 steps)."""
    return float(np.interp(conf, px, np.asarray(curve).reshape(-1)))


def coreml_latency(mlpackage: Path, image: Path, runs: int = 30) -> float | None:
    try:
        import coremltools as ct
        from PIL import Image
    except ImportError:
        return None
    model = ct.models.MLModel(str(mlpackage), compute_units=ct.ComputeUnit.ALL)
    spec = model.get_spec()
    size = spec.description.input[0].type.imageType
    img = Image.open(image).convert("RGB").resize((size.width, size.height))
    feed = {"image": img, "iouThreshold": 0.45, "confidenceThreshold": 0.25}
    for _ in range(5):  # warm-up (first calls compile for the Neural Engine)
        model.predict(feed)
    times = []
    for _ in range(runs):
        t = time.perf_counter()
        model.predict(feed)
        times.append((time.perf_counter() - t) * 1000)
    return round(statistics.median(times), 2)


def false_alarms(model: YOLO, device: str, per_kind: int = 40, seed: int = 99) -> dict[str, object]:
    """Share of door-FREE scenes (walls, blurred views, wood/brick/tile) where the model reports a
    door at the app's confidence. Same generators as add_hard_negatives.py, different seed, so
    none of these images were used in training."""
    import add_hard_negatives as hn

    rng = np.random.default_rng(seed)
    negatives = sorted((DATA / "images" / "val").glob("*.jpg"))
    labels = DATA / "labels" / "val"
    door_free = [p for p in negatives if (labels / f"{p.stem}.txt").exists() and (labels / f"{p.stem}.txt").stat().st_size == 0]
    kinds = {
        "flat": lambda: hn.flat(rng),
        "blurred_photo": lambda: hn.blurred_photo(rng, door_free),
        "textured": lambda: [hn.wood, hn.bricks, hn.tiles][int(rng.integers(3))](rng),
    }
    result: dict[str, object] = {}
    for kind, make in kinds.items():
        images = [img for img in (make() for _ in range(per_kind)) if img is not None]
        fired = 0
        for img in images:
            boxes = model.predict(img, conf=APP_CONFIDENCE, device=device, verbose=False)[0].boxes
            fired += int(len(boxes) > 0)
        result[kind] = round(fired / max(1, len(images)), 3)
    result["images_per_kind"] = per_kind
    # and the real thing: the Open Images validation photos that have no door (never trained on)
    fired = sum(
        int(len(model.predict(str(p), conf=APP_CONFIDENCE, device=device, verbose=False)[0].boxes) > 0)
        for p in door_free
    )
    result["real_door_free_val_photos"] = {"fired": fired, "of": len(door_free), "rate": round(fired / max(1, len(door_free)), 3)}
    result["confidence"] = APP_CONFIDENCE
    return result


def main() -> None:
    weights = EXPORT / "door-yolo.pt"
    if not weights.exists():
        raise SystemExit("export/door-yolo.pt is missing: run train.py first")
    device = "mps" if torch.backends.mps.is_available() else "cpu"
    model = YOLO(str(weights))

    m = model.val(
        data=str(DATA / "data.yaml"),
        split="val",
        imgsz=640,
        batch=16,
        device=device,
        plots=True,
        project=str(RUNS),
        name="eval",
        exist_ok=True,
    )
    box = m.box
    curves = {ylabel: (np.asarray(x), np.asarray(y)) for x, y, _xlabel, ylabel in m.curves_results}
    px, f1 = curves["F1"]
    _, p_curve = curves["Precision"]
    _, r_curve = curves["Recall"]
    f1_flat = np.asarray(f1).reshape(-1)
    best_i = int(np.argmax(f1_flat))

    labels = sorted((DATA / "labels" / "val").glob("*.txt"))
    instances = sum(len(p.read_text().splitlines()) for p in labels)

    door_labels = [p for p in labels if p.stat().st_size > 0]
    door_images = [DATA / "images" / "val" / f"{p.stem}.jpg" for p in door_labels]

    # Single-image latency on this Mac's GPU, as the phone would run it (batch 1).
    model.predict(str(door_images[0]), imgsz=640, device=device, verbose=False)  # warm-up
    single = [
        model.predict(str(img), imgsz=640, device=device, verbose=False)[0].speed["inference"]
        for img in door_images[1:60]
    ]
    mlpackage = EXPORT / "DoorYOLO.mlpackage"

    metrics = {
        "model": "door-yolo (Ultralytics YOLO nano fine-tuned on Open Images 'Door')",
        "weights": "export/door-yolo.pt",
        "eval_split": "val = Open Images V7 validation subset (never used for training)",
        "val_images": len(labels),
        "val_images_with_doors": len(door_labels),
        "val_door_instances": instances,
        "imgsz": 640,
        "precision": round(float(box.mp), 4),
        "recall": round(float(box.mr), 4),
        "mAP50": round(float(box.map50), 4),
        "mAP50_95": round(float(box.map), 4),
        "best_f1": {
            "confidence": round(float(px[best_i]), 3),
            "f1": round(float(f1_flat[best_i]), 4),
            "precision": round(at_confidence(px, p_curve, float(px[best_i])), 4),
            "recall": round(at_confidence(px, r_curve, float(px[best_i])), 4),
        },
        "at_app_confidence": {
            "confidence": APP_CONFIDENCE,
            "precision": round(at_confidence(px, p_curve, APP_CONFIDENCE), 4),
            "recall": round(at_confidence(px, r_curve, APP_CONFIDENCE), 4),
        },
        "false_alarm_rate_on_door_free_scenes": false_alarms(model, device),
        "latency_ms": {
            "pytorch_mps_batch16_per_image": round(float(m.speed["inference"]), 2),
            "pytorch_mps_batch1_median": round(statistics.median(single), 2),
            "coreml_mac_all_units_median": coreml_latency(mlpackage, door_images[0]) if mlpackage.exists() else None,
            "note": f"Measured on this Mac ({platform.machine()}), not on an iPhone.",
        },
        "versions": {"torch": torch.__version__, "ultralytics": ultralytics.__version__},
        "measured_at": datetime.now(UTC).isoformat(timespec="seconds"),
    }
    EXPORT.mkdir(exist_ok=True)
    (EXPORT / "metrics.json").write_text(json.dumps(metrics, indent=2) + "\n")
    print(json.dumps(metrics, indent=2))


if __name__ == "__main__":
    main()
