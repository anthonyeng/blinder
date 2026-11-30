"""Box math and drawing for the live verifier.

Boxes are normalized [x1, y1, x2, y2] on the portrait frame (0..1, origin top-left), the same as
the phone's `detections` packets (docs/API.md, "Item detection").
"""

from __future__ import annotations

import base64
import io
from collections.abc import Sequence
from typing import Any

from PIL import Image, ImageDraw, ImageFont

Box = list[float]

MAX_SIDE = 1024  # Claude sees the frame at most this big (1080x1920 -> 576x1024)
MIN_AREA = 0.0004  # a box smaller than this (normalized) is noise
# Bright, distinct box colours that read on any background; box n uses COLOURS[(n - 1) % len].
COLOURS = ["#ffd400", "#00e5ff", "#ff4fd8", "#7dff4a", "#ff8a00", "#b48cff"]


def clean_box(raw: Any) -> Box | None:
    """A valid normalized box from untrusted input (clamped to the frame), else None."""
    if not isinstance(raw, Sequence) or isinstance(raw, str) or len(raw) != 4:
        return None
    try:
        x1, y1, x2, y2 = (min(1.0, max(0.0, float(v))) for v in raw)
    except (TypeError, ValueError):
        return None
    if x2 <= x1 or y2 <= y1 or (x2 - x1) * (y2 - y1) < MIN_AREA:
        return None
    return [round(x1, 4), round(y1, 4), round(x2, 4), round(y2, 4)]


def iou(a: Sequence[float] | None, b: Sequence[float] | None) -> float:
    if not a or not b:
        return 0.0
    w = min(a[2], b[2]) - max(a[0], b[0])
    h = min(a[3], b[3]) - max(a[1], b[1])
    if w <= 0 or h <= 0:
        return 0.0
    shared = w * h
    union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - shared
    return shared / union if union > 0 else 0.0


def fit_size(width: int, height: int, max_side: int = MAX_SIDE) -> tuple[int, int]:
    """The size to send: the longest side at most `max_side`, never enlarged."""
    scale = min(1.0, max_side / max(width, height))
    return max(1, round(width * scale)), max(1, round(height * scale))


def pixel_to_normalized(raw: Any, width: int, height: int) -> Box | None:
    """Claude gives a missed object's box in pixels of the image it saw. If all four numbers are
    at most 1 it answered in fractions after all; accept that too."""
    if not isinstance(raw, Sequence) or isinstance(raw, str) or len(raw) != 4:
        return None
    try:
        values = [float(v) for v in raw]
    except (TypeError, ValueError):
        return None
    if all(0.0 <= v <= 1.0 for v in values):
        return clean_box(values)
    return clean_box([values[0] / width, values[1] / height, values[2] / width, values[3] / height])


def crop_box(box: Sequence[float], pad: float = 0.1) -> Box:
    """`box` grown by `pad` of its size on each side (context helps a classifier), clamped."""
    w, h = box[2] - box[0], box[3] - box[1]
    return [
        round(max(0.0, box[0] - pad * w), 4),
        round(max(0.0, box[1] - pad * h), 4),
        round(min(1.0, box[2] + pad * w), 4),
        round(min(1.0, box[3] + pad * h), 4),
    ]


def to_pixels(box: Sequence[float], width: int, height: int) -> tuple[int, int, int, int]:
    """Normalized box -> integer pixel rectangle (left, top, right, bottom), at least 1x1."""
    left = round(box[0] * width)
    top = round(box[1] * height)
    right = max(left + 1, round(box[2] * width))
    bottom = max(top + 1, round(box[3] * height))
    return left, top, min(width, right), min(height, bottom)


def _font(size: int) -> ImageFont.ImageFont | ImageFont.FreeTypeFont:
    try:
        return ImageFont.load_default(size=size)
    except TypeError:  # Pillow < 10.1 has one fixed-size bitmap font
        return ImageFont.load_default()


def draw_numbered(image: Image.Image, boxes: Sequence[tuple[int, Sequence[float]]]) -> Image.Image:
    """A copy of `image` with each (number, box) drawn as a coloured rectangle and a numbered tag
    at its top-left corner (inside the frame), so Claude can refer to boxes by number."""
    out = image.convert("RGB").copy()
    draw = ImageDraw.Draw(out)
    width, height = out.size
    line = max(2, round(max(width, height) / 340))
    font = _font(max(14, round(max(width, height) / 42)))
    for n, box in boxes:
        colour = COLOURS[(n - 1) % len(COLOURS)]
        left, top, right, bottom = to_pixels(box, width, height)
        draw.rectangle((left, top, right - 1, bottom - 1), outline=colour, width=line)
        tag = str(n)
        tl, tt, tr, tb = draw.textbbox((0, 0), tag, font=font)
        tw, th = tr - tl + 8, tb - tt + 6
        tx = min(max(0, left), width - tw)
        ty = top - th if top - th >= 0 else min(top, height - th)
        draw.rectangle((tx, ty, tx + tw, ty + th), fill="black", outline=colour, width=1)
        draw.text((tx + 4 - tl, ty + 3 - tt), tag, fill=colour, font=font)
    return out


def jpeg_b64(image: Image.Image, quality: int = 82) -> str:
    buffer = io.BytesIO()
    image.convert("RGB").save(buffer, format="JPEG", quality=quality)
    return base64.standard_b64encode(buffer.getvalue()).decode("ascii")


def jpeg_bytes(image: Image.Image, quality: int = 88) -> bytes:
    buffer = io.BytesIO()
    image.convert("RGB").save(buffer, format="JPEG", quality=quality)
    return buffer.getvalue()
