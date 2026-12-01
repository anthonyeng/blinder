"""Fine-tune the Everyday detector on the M5 GPU (device mps).

Starts from weights/yolov8m-oiv7-everyday-init.pt (make_init.py: YOLOv8m-oiv7 cut to our 80 classes),
imgsz 640, AdamW at a low learning rate (the head already knows 78 of the 80 classes), handheld-camera
augmentations (augment_phone.py + rotation, scale, brightness), early stopping, a time budget, and a
checkpoint every epoch (runs/everyday/weights/last.pt; --resume continues it).

    uv run --project . python train.py --hours 2.5 --batch 4 --no-val
    uv run --project . python train.py --resume

Gemini-labelled photos (gemini_label.py: every instance of the 80 classes boxed, so the plain loss is valid), exactly
5 epochs (--hours 0: with a time budget Ultralytics re-computes the epoch count to fill it), BatchNorm statistics kept
from the pretrained model (--freeze-bn, see freeze_bn) and 2 dataloader processes to spare memory:

    uv run --project . python train.py --data data_gemini/data_gemini.yaml --plain-loss --lr 0.0001 --batch 4 \
        --no-val --epochs 5 --hours 0 --freeze-bn --workers 2 --name everyday-gemini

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


def freeze_bn() -> None:
    """Keep every BatchNorm layer in eval mode while training: it normalises with the pretrained running statistics and
    never updates them (its scale and shift still train). With batch 4 the statistics drift: updating them alone, no
    weight change, took the init model from 0.644 to 0.543 mAP50 on 300 test photos (12-01; MPS and CPU alike)."""
    from torch import nn
    from ultralytics.engine.trainer import BaseTrainer

    original = BaseTrainer._model_train  # model.train() at the start of every epoch
    if getattr(original, "frozen_bn", False):
        return

    def model_train(self) -> None:
        original(self)
        for m in self.model.modules():
            if isinstance(m, nn.BatchNorm2d):
                m.eval()

    model_train.frozen_bn = True
    BaseTrainer._model_train = model_train


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--init", default=str(HERE / "weights" / "yolov8m-oiv7-everyday-init.pt"))
    ap.add_argument("--data", default=str(HERE / "data" / "data.yaml"), help="dataset yaml (relative to this folder)")
    ap.add_argument("--hours", type=float, default=2.5, help="time budget; 0 = none, run exactly --epochs")
    ap.add_argument("--epochs", type=int, default=30)
    ap.add_argument("--batch", type=int, default=16)
    ap.add_argument("--name", default="everyday")
    ap.add_argument("--resume", action="store_true")
    ap.add_argument("--lr", type=float, default=0.0002)
    ap.add_argument("--plain-loss", action="store_true", help="Ultralytics' class loss instead of federated.py")
    ap.add_argument("--warmup", type=float, default=0.3, help="warmup epochs")
    ap.add_argument("--no-val", action="store_true", help="no validation between epochs (less memory; evaluate.py after)")
    ap.add_argument("--freeze-bn", action="store_true", help="BatchNorm keeps its pretrained statistics (freeze_bn)")
    ap.add_argument("--workers", type=int, default=6, help="dataloader processes (fewer = less memory)")
    a = ap.parse_args()
    augment_phone.install()
    if not a.plain_loss:
        federated.install()
    if a.freeze_bn:
        freeze_bn()
    if a.resume:
        YOLO(str(HERE / "runs" / a.name / "weights" / "last.pt")).train(resume=True)
        return
    YOLO(a.init).train(
        data=str((HERE / a.data).resolve()),
        imgsz=640,
        epochs=a.epochs,
        time=a.hours or None,
        patience=6,
        batch=a.batch,
        device="mps",
        workers=a.workers,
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
