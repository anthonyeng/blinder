"""Make the starting checkpoint: YOLOv8m-oiv7 (600 Open Images classes) cut down to our 80 classes.

The backbone, neck and box branch are kept as they are. The final 1x1 classification conv of each
detection scale keeps only the rows of our classes (for a merged class, the row of its first Open Images
name), so training starts from the Open Images model's own knowledge of those 78 classes. Wallet and key
have no Open Images class: their rows start as the mean of all rows with the usual low prior bias.

    uv run --project ../door-yolo python make_init.py [--base yolov8m-oiv7]
"""

from __future__ import annotations

import argparse
import copy
import math
from pathlib import Path

import torch
from torch import nn

from classes import CLASSES, NAMES

HERE = Path(__file__).resolve().parent
W = HERE.parent / "weights" / "yolo"
OUT = HERE / "weights"


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", default="yolov8m-oiv7")
    a = ap.parse_args()
    ckpt = torch.load(W / f"{a.base}.pt", map_location="cpu", weights_only=False)
    model = copy.deepcopy(ckpt["model"]).float()
    names = model.names  # {idx: OI name}
    idx_of = {n: i for i, n in names.items()}
    rows = []
    for label, (oi_names, _, _) in CLASSES.items():
        rows.append(idx_of[oi_names[0]] if oi_names else None)
    head = model.model[-1]
    for seq in head.cv3:
        old: nn.Conv2d = seq[-1]
        new = nn.Conv2d(old.in_channels, len(NAMES), 1, bias=True)
        with torch.no_grad():
            mean_w = old.weight.mean(0)
            for j, r in enumerate(rows):
                if r is None:
                    new.weight[j] = mean_w
                    new.bias[j] = math.log(5 / len(NAMES) / (640 / 16) ** 2)  # Ultralytics' prior for cls bias
                else:
                    new.weight[j] = old.weight[r]
                    new.bias[j] = old.bias[r]
        seq[-1] = new
    head.nc = len(NAMES)
    head.no = head.nc + head.reg_max * 4
    model.nc = len(NAMES)
    model.yaml["nc"] = len(NAMES)
    model.names = dict(enumerate(NAMES))
    OUT.mkdir(exist_ok=True)
    out = OUT / f"{a.base}-everyday-init.pt"
    ck = {k: v for k, v in ckpt.items() if k not in ("ema", "optimizer", "train_results")}
    ck.update(model=model.half(), ema=None, optimizer=None, epoch=-1, best_fitness=None)
    torch.save(ck, out)
    print("saved", out, "rows from", {NAMES[j]: names[r] for j, r in enumerate(rows) if r is not None and j < 6}, "...")


if __name__ == "__main__":
    main()
