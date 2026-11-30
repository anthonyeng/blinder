"""Round 1, step 3: fine-tune YOLOE-11m (the phone's YOLOE-Blinder) on the cleaned Claude labels, keeping its
1,360-name vocabulary.

    models/claude-teacher/finetune/py.sh train.py --run neck --freeze neck --epochs 40
    models/claude-teacher/finetune/py.sh train.py --run head --freeze head --epochs 40

Method: Ultralytics' text-prompt YOLOE trainer (YOLOETrainerFromScratch = YOLOE's own pre-training recipe) on
our one dataset, starting from yoloe-11m-seg.pt's weights loaded into the DETECT architecture (yoloe-11.yaml;
the mask branch is not loaded, as in yoloe_blinder.detect_only). The class head is NOT fused during training:
each image gets the MobileCLIP text embeddings of its positive classes plus random negative class names
(RandomLoadText), and the class score is the contrastive product of the box's visual embedding and the text
embedding. The text side is frozen (MobileCLIP is never trained; the head's text projection `reprta` is
frozen too), so after training the full 1,360-name list can be fused into the head exactly like the shipped
model (export.py) and every name the fine-tune never saw still works.

--freeze neck: backbone (layers 0-10) frozen; neck + detect head trained (box branch cv2, visual-embedding
               branch cv3, contrastive scale/bias cv4).
--freeze head: layers 0-22 frozen; only the detect head trained.
--freeze cls:  layers 0-22 AND the box branch cv2 frozen; only the classification side trained (cv3 visual
               embedding + cv4 contrastive scale/bias), "linear probing"-like. Chosen for round 1: the label boxes
               are YOLOE-11m's own boxes (Claude only named / kept / renamed them), so there is no box geometry to
               learn, and moving the box branch only drifts away from it (seen in the `neck` run: val mAP50-95
               fell from 67.3 to 49-62).

Augmentation for a blind user's handheld phone, on top of Ultralytics' mosaic / HSV / flip / scale:
rotation +-10 deg, scale 0.6, brightness (hsv_v) 0.5, and HandheldCamera: motion blur (p 0.3), low light =
gamma darkening + sensor noise (p 0.3), defocus blur (p 0.15). Early stopping on val (patience), best.pt by
Ultralytics' val fitness. The TEST split is never read here.
"""

from __future__ import annotations

import argparse
import json
import os
import random
import time
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
TEACHER = HERE.parent
FT1 = TEACHER / "data" / "ft1"
RUNS = FT1 / "runs"
PT_DIR = TEACHER.parent / "weights" / "yolo"
CLIP_DIR = PT_DIR / "clip"  # mobileclip_blt.ts: Ultralytics looks for it in the working directory


class HandheldCamera:
    """Image-only degradations of a handheld phone camera (labels unchanged). Works on labels['img'], BGR uint8."""

    def __init__(self, p_motion: float = 0.3, p_dark: float = 0.3, p_defocus: float = 0.15) -> None:
        self.p_motion, self.p_dark, self.p_defocus = p_motion, p_dark, p_defocus

    def __call__(self, labels: dict) -> dict:
        import cv2

        img = labels["img"]
        if random.random() < self.p_motion:  # straight-line motion blur, random length and direction
            k = random.choice([5, 7, 9, 11, 13, 15])
            kernel = np.zeros((k, k), np.float32)
            kernel[k // 2, :] = 1.0
            rot = cv2.getRotationMatrix2D((k / 2 - 0.5, k / 2 - 0.5), random.uniform(0, 180), 1.0)
            kernel = cv2.warpAffine(kernel, rot, (k, k))
            kernel /= max(kernel.sum(), 1e-6)
            img = cv2.filter2D(img, -1, kernel)
        if random.random() < self.p_defocus:
            k = random.choice([3, 5, 7])
            img = cv2.GaussianBlur(img, (k, k), 0)
        if random.random() < self.p_dark:  # low light: darker, then the noise a phone adds when it brightens
            gamma = random.uniform(1.4, 2.6)
            f = (img.astype(np.float32) / 255.0) ** gamma
            f += np.random.normal(0, random.uniform(0.01, 0.04), f.shape).astype(np.float32)
            img = (np.clip(f, 0, 1) * 255).astype(np.uint8)
        labels["img"] = np.ascontiguousarray(img)
        return labels


def patch_transforms() -> None:
    """Insert HandheldCamera before Format in every training pipeline (also after close_mosaic rebuilds it)."""
    from ultralytics.data.augment import Format
    from ultralytics.data.dataset import YOLOMultiModalDataset

    if getattr(YOLOMultiModalDataset, "_handheld", False):
        return
    original = YOLOMultiModalDataset.build_transforms

    def build_transforms(self, hyp=None):  # type: ignore[no-untyped-def]
        t = original(self, hyp)
        if self.augment:
            i = next(k for k, x in enumerate(t.transforms) if isinstance(x, Format))
            t.insert(i, HandheldCamera())
        return t

    YOLOMultiModalDataset.build_transforms = build_transforms
    YOLOMultiModalDataset._handheld = True


_CLIP: dict = {}


def patch_text_encoder() -> None:
    """MobileCLIP's TorchScript cannot be loaded on MPS (float64 constants): encode text on the CPU, then move the
    embeddings to the model's device. Same numbers, the text encoder is frozen anyway."""
    import torch
    from ultralytics.nn.tasks import YOLOEModel

    def get_text_pe(self, text, batch=80, cache_clip_model=False, without_reprta=False):  # type: ignore[no-untyped-def]
        from ultralytics.nn.text_model import build_text_model

        param = next(self.model.parameters())
        if "m" not in _CLIP:
            _CLIP["m"] = build_text_model(getattr(self, "text_model", "mobileclip:blt"), device=torch.device("cpu"))
        clip = _CLIP["m"]
        with torch.no_grad():
            feats = torch.cat([clip.encode_text(t).detach() for t in clip.tokenize(text).split(batch)], dim=0)
            feats = feats.reshape(-1, len(text), feats.shape[-1]).to(param.device, param.dtype)
            if without_reprta:
                return feats
            return self.model[-1].get_tpe(feats)

    YOLOEModel.get_text_pe = get_text_pe


def make_trainer():  # type: ignore[no-untyped-def]
    from ultralytics.models.yolo.yoloe import YOLOETrainerFromScratch

    class FT1Trainer(YOLOETrainerFromScratch):
        """Model.load() rebuilds the head at the checkpoint's width and leaves head.nc = 80; every image carries
        min(nc, 80) = 63 text slots here (all our names: positives + negatives, no padding), so set it back."""

        def get_model(self, cfg=None, weights=None, verbose=True):  # type: ignore[no-untyped-def]
            model = super().get_model(cfg, weights, verbose)
            head = model.model[-1]
            head.nc = min(self.data["nc"], 80)
            head.no = head.nc + head.reg_max * 4
            return model

    return FT1Trainer


def freeze_list(mode: str) -> list:
    head = 23  # yoloe-11: layers 0-10 backbone, 11-22 neck, 23 YOLOEDetect
    always = [f"{head}.reprta", f"{head}.savpe"]  # text projection (keeps the 1,360 embeddings valid), visual prompts
    if mode == "neck":
        return [*range(11), *always]
    if mode == "head":
        return [*range(head), *always]
    if mode == "cls":  # classification side only: box branch cv2 frozen too
        return [*range(head), *always, f"{head}.cv2"]
    raise ValueError(mode)


def val_only(weights: str) -> None:
    """Ultralytics' YOLOE text-prompt validator on the VAL split, the epoch-0 reference for the training curve."""
    from ultralytics import YOLOE

    patch_text_encoder()
    os.chdir(CLIP_DIR)
    if weights == "base":
        model = YOLOE("yoloe-11m.yaml")
        model.load(str(PT_DIR / "yoloe-11m-seg.pt"))
    else:
        model = YOLOE(weights)
    m = model.val(data=str(FT1 / "data.yaml"), split="val", imgsz=640, batch=8, device="mps", plots=False,
                  project=str(RUNS), name="val_" + Path(weights).parent.parent.name if weights != "base" else "val_base",
                  exist_ok=True)
    print(f"VAL {weights}: mAP50 {m.box.map50:.3f} mAP50-95 {m.box.map:.3f} P {m.box.mp:.3f} R {m.box.mr:.3f}")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--run", required=True)
    ap.add_argument("--freeze", choices=["neck", "head", "cls"], default="neck")
    ap.add_argument("--epochs", type=int, default=40)
    ap.add_argument("--patience", type=int, default=10)
    ap.add_argument("--batch", type=int, default=8)
    ap.add_argument("--lr0", type=float, default=5e-4)
    ap.add_argument("--hours", type=float, default=0.0, help="hard time cap (Ultralytics `time`), 0 = none")
    ap.add_argument("--val-only", metavar="WEIGHTS", help="'base' (untouched yoloe-11m) or a best.pt: val split only")
    a = ap.parse_args()
    if a.val_only:
        return val_only(a.val_only)

    from ultralytics import YOLOE
    patch_transforms()
    patch_text_encoder()
    os.chdir(CLIP_DIR)
    model = YOLOE("yoloe-11m.yaml")
    model.load(str(PT_DIR / "yoloe-11m-seg.pt"))  # transfers every matching weight (mask branch has no match)
    data_yaml = str(FT1 / "data.yaml")
    t0 = time.time()
    kwargs = dict(
        data={"train": {"yolo_data": [data_yaml]}, "val": {"yolo_data": [data_yaml]}},
        trainer=make_trainer(), epochs=a.epochs, patience=a.patience, batch=a.batch, imgsz=640,
        device="mps", workers=4, cache=False, project=str(RUNS), name=a.run, exist_ok=True, seed=0,
        optimizer="AdamW", lr0=a.lr0, lrf=0.1, cos_lr=True, momentum=0.9, weight_decay=0.025, warmup_epochs=2,
        warmup_bias_lr=0.0, close_mosaic=5, freeze=freeze_list(a.freeze), amp=False, plots=False, val=True,
        # handheld camera: tilt, distance, light; no vertical flip (the phone is held upright)
        degrees=10.0, scale=0.6, translate=0.1, shear=2.0, perspective=0.0005, fliplr=0.5, flipud=0.0,
        hsv_h=0.015, hsv_s=0.6, hsv_v=0.5, mosaic=1.0, mixup=0.0,
    )
    if a.hours:
        kwargs["time"] = a.hours

    def disk_guard(trainer):  # type: ignore[no-untyped-def]
        """The Mac's disk is ~99% full (swap + the live server share it): stop cleanly below 2 GB free."""
        import shutil

        free = shutil.disk_usage(str(RUNS)).free / 1e9
        if free < 2.0:
            print(f"DISK GUARD: {free:.1f} GB free, stopping after this epoch", flush=True)
            trainer.stop = True

    model.add_callback("on_fit_epoch_end", disk_guard)
    model.train(**kwargs)
    minutes = (time.time() - t0) / 60
    log = RUNS / "train_log.jsonl"
    with log.open("a") as f:
        f.write(json.dumps({"run": a.run, "freeze": a.freeze, "epochs": a.epochs, "lr0": a.lr0, "batch": a.batch,
                            "minutes": round(minutes, 1), "best": str(RUNS / a.run / "weights" / "best.pt")}) + "\n")
    print(f"done {a.run} in {minutes:.1f} min")


if __name__ == "__main__":
    main()
