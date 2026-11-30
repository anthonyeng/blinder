"""C. VERIFY glue: grounded boxes -> crop questions -> Claude's verdicts -> kept labels."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any

from .claude import CropQuestion, Verdict
from .ground import Box, same_object
from .images import crop_with_context, to_b64

CROPS_PER_REQUEST = 12  # ~12 x 200 image tokens + instructions per call; fewer calls, less repeated overhead


@dataclass
class Label:
    name: str
    xyxy: tuple[float, float, float, float]
    conf: float
    status: str  # confirmed | corrected
    asked_as: str


def make_questions(image: Any, boxes: list[Box]) -> list[CropQuestion]:
    """Crop numbers are 1-based positions in `boxes`."""
    return [CropQuestion(i + 1, b.name, to_b64(crop_with_context(image, b.xyxy), quality=75)) for i, b in enumerate(boxes)]


def chunk(questions: list[CropQuestion], size: int = CROPS_PER_REQUEST) -> list[list[CropQuestion]]:
    return [questions[i : i + size] for i in range(0, len(questions), size)]


def apply_verdicts(boxes: list[Box], verdicts: dict[int, Verdict]) -> list[Label]:
    """Keep confirmed boxes and corrected ones (renamed); drop 'no' and unanswered.

    After corrections two boxes can end up with the same name on the same object (e.g. YOLOE
    found it as "door" and as "gate", Claude said both are a "gate"): keep the more confident one.
    """
    labels: list[Label] = []
    for i, box in enumerate(boxes):
        v = verdicts.get(i + 1)
        if v is None or v.verdict == "no":
            continue
        if v.verdict == "yes":
            labels.append(Label(box.name, box.xyxy, box.conf, "confirmed", box.name))
        elif v.verdict == "other" and v.correct_name:
            labels.append(Label(v.correct_name, box.xyxy, box.conf, "corrected", box.name))
    labels.sort(key=lambda lb: lb.conf, reverse=True)
    kept: list[Label] = []
    for lb in labels:
        if any(k.name == lb.name and same_object(k.xyxy, lb.xyxy) for k in kept):
            continue
        kept.append(lb)
    return kept
