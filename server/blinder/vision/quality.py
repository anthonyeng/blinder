"""Per-frame image measurements used to pick useful frames (OpenCV + NumPy).

All measurements run on a downscaled grey copy (480 px wide) so they are cheap
(~2 ms per frame) and comparable between phones with different resolutions.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any

import cv2
import numpy as np
import numpy.typing as npt

ANALYSIS_WIDTH = 480
THUMB_SIZE = (64, 36)  # (width, height) of the thumbnail used for "is this new?"

Image = npt.NDArray[Any]  # a BGR image (uint8) as OpenCV returns it


@dataclass(frozen=True)
class FrameQuality:
    sharpness: float  # variance of the Laplacian: high = crisp edges, low = motion blur / out of focus
    brightness: float  # mean luminance, 0 (black) .. 1 (white)
    informativeness: float  # share of edge pixels (Canny), 0..1: a blank wall is ~0.01, a street ~0.1
    thumb: npt.NDArray[Any]  # small blurred grey thumbnail (float32) for novelty


def to_gray_small(bgr: Image) -> Image:
    h, w = bgr.shape[:2]
    if w > ANALYSIS_WIDTH:
        scale = ANALYSIS_WIDTH / w
        bgr = cv2.resize(bgr, (ANALYSIS_WIDTH, max(1, round(h * scale))), interpolation=cv2.INTER_AREA)
    return cv2.cvtColor(bgr, cv2.COLOR_BGR2GRAY)


def analyze(bgr: Image) -> FrameQuality:
    gray = to_gray_small(bgr)
    sharpness = float(cv2.Laplacian(gray, cv2.CV_64F).var())
    brightness = float(gray.mean()) / 255.0
    edges = cv2.Canny(gray, 100, 200)
    informativeness = float(np.count_nonzero(edges)) / edges.size
    small = cv2.resize(gray, THUMB_SIZE, interpolation=cv2.INTER_AREA).astype(np.float32)
    thumb: npt.NDArray[Any] = cv2.GaussianBlur(small, (3, 3), 0)
    return FrameQuality(sharpness, brightness, informativeness, thumb)


def novelty(thumb: npt.NDArray[Any], reference: npt.NDArray[Any] | None) -> float:
    """How different this frame is from the last kept one: mean absolute difference, 0..1.

    Brightness changes (auto-exposure) should not count as "new", so both thumbnails are
    normalized to the same mean first.
    """
    if reference is None:
        return 1.0
    a = thumb - thumb.mean()
    b = reference - reference.mean()
    return float(np.abs(a - b).mean()) / 255.0
