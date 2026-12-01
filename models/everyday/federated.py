"""Federated class loss for partly-labelled photos (Open Images V7 and LVIS).

Open Images and LVIS box every instance of the classes checked in a photo, but not every class: a photo picked
for "wallet" can show three unlabelled people. Ultralytics' class loss treats every unlabelled object as
background, so fine-tuning taught the model to stop seeing them (12-01: the pretrained head started at class
loss 5.3 for correctly spotting unlabelled objects, and one epoch took held-out mAP50 from 0.58 to 0.12).

Here each photo's class loss covers only the classes it has boxes for (all instances of those are boxed);
the other classes get no loss in that photo. Ultralytics' own `class_weights` hook carries the mask, so the
box and DFL losses and the assigner are untouched. Use with mosaic off: a mosaic would mix photos whose
labelled classes differ.
"""

from __future__ import annotations

from typing import Any

import torch
import ultralytics.utils.loss as loss_module


def class_mask(batch: dict[str, Any], batch_size: int, nc: int, device: torch.device) -> torch.Tensor:
    """(batch_size, 1, nc): 1 where the photo has at least one box of that class."""
    mask = torch.zeros(batch_size, 1, nc, device=device)
    idx = batch["batch_idx"].view(-1).long().to(device)
    cls = batch["cls"].view(-1).long().to(device)
    if idx.numel():
        mask[idx, 0, cls] = 1.0
    return mask


def install() -> None:
    cls = loss_module.v8DetectionLoss
    if getattr(cls, "_federated", False):
        return
    original = cls.get_assigned_targets_and_loss

    def federated(self: Any, preds: dict[str, torch.Tensor], batch: dict[str, Any], **kw: Any) -> tuple:
        mask = class_mask(batch, preds["scores"].shape[0], self.nc, self.device)
        saved = self.class_weights
        self.class_weights = mask if saved is None else mask * saved
        try:
            return original(self, preds, batch, **kw)
        finally:
            self.class_weights = saved

    cls.get_assigned_targets_and_loss = federated
    cls._federated = True
