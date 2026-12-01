"""Fine-tune the Everyday detector on the M5 GPU (device mps).

Starts from weights/yolov8m-oiv7-everyday-init.pt (make_init.py: YOLOv8m-oiv7 cut to our 80 classes),
imgsz 640, AdamW at a low learning rate (the head already knows 78 of the 80 classes), handheld-camera
augmentations (augment_phone.py + rotation, scale, brightness), early stopping, a time budget, and a
checkpoint every epoch (runs/everyday/weights/last.pt; --resume continues it).

    uv run --project . python train.py --hours 2.5 --batch 4 --no-val
    uv run --project . python train.py --resume

Train with this folder's env (PyTorch >= 2.9): PyTorch 2.7.1 in ../door-yolo leaks ~30 MB per step on the Apple GPU
(41 GB after one epoch). Evaluate and export with ../door-yolo as before.

On a 16 GB Mac, batch 16 filled the disk with swap and batch 8 was killed by macOS while validating (12-01):
batch 4 without per-epoch validation is what fits next to the user's apps.
"""

from __future__ import annotations

import argparse
from pathlib import Path

import augment_phone
import federated
from ultralytics import YOLO

HERE = Path(__file__).resolve().parent


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--init", default=str(HERE / "weights" / "yolov8m-oiv7-everyday-init.pt"))
    ap.add_argument("--hours", type=float, default=2.5)
    ap.add_argument("--epochs", type=int, default=30)
    ap.add_argument("--batch", type=int, default=16)
    ap.add_argument("--name", default="everyday")
    ap.add_argument("--resume", action="store_true")
    ap.add_argument("--lr", type=float, default=0.0002)
    ap.add_argument("--plain-loss", action="store_true", help="Ultralytics' class loss instead of federated.py")
    ap.add_argument("--warmup", type=float, default=0.3, help="warmup epochs")
    ap.add_argument("--no-val", action="store_true", help="no validation between epochs (less memory; evaluate.py after)")
    a = ap.parse_args()
    augment_phone.install()
    if not a.plain_loss:
        federated.install()
    if a.resume:
        YOLO(str(HERE / "runs" / a.name / "weights" / "last.pt")).train(resume=True)
        return
    YOLO(a.init).train(
        data=str(HERE / "data" / "data.yaml"),
        imgsz=640,
        epochs=a.epochs,
        time=a.hours,
        patience=6,
        batch=a.batch,
        device="mps",
        workers=6,
        optimizer="AdamW",
        lr0=a.lr,
        lrf=0.1,
        cos_lr=True,
        # Short warmup, and biases warm up from 0, not Ultralytics' 0.1: with AdamW a bias lr of 0.1 moves every
        # bias by ~0.1 per step and wrecked the pretrained head in epoch 1 (mAP50 0.38 -> 0.12, 12-01).
        warmup_epochs=a.warmup,
        warmup_bias_lr=0.0,
        weight_decay=0.0005,
        degrees=7,
        translate=0.1,
        scale=0.5,
        hsv_v=0.5,
        fliplr=0.5,
        # federated.py needs one photo per training image: a mosaic mixes photos with different labelled classes
        mosaic=1.0 if a.plain_loss else 0.0,
        close_mosaic=4,
        mixup=0.0,
        project=str(HERE / "runs"),
        name=a.name,
        exist_ok=True,
        plots=False,
        val=not a.no_val,
        seed=11,
        amp=False,
    )


if __name__ == "__main__":
    main()
