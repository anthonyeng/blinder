"""Fix dark frames before OCR and Claude see them (OpenCV).

CLAHE (contrast-limited adaptive histogram equalization) on the lightness channel
lifts detail in shadows without blowing out bright areas; a gamma curve then brings
the overall brightness to a normal level.
"""

from __future__ import annotations

import math

import cv2
import numpy as np

from blinder.vision.quality import Image

DARK_THRESHOLD = 0.32  # mean luminance below this gets enhanced
TARGET_BRIGHTNESS = 0.45


def needs_enhancement(brightness: float) -> bool:
    return brightness < DARK_THRESHOLD


def enhance_dark(bgr: Image) -> Image:
    lab = cv2.cvtColor(bgr, cv2.COLOR_BGR2LAB)
    lightness, a, b = cv2.split(lab)
    clahe = cv2.createCLAHE(clipLimit=2.5, tileGridSize=(8, 8))
    lightness = clahe.apply(lightness)

    mean = max(float(lightness.mean()) / 255.0, 1e-3)
    if mean < TARGET_BRIGHTNESS:
        # gamma < 1 brightens; clamp so we never invent detail out of pure noise
        gamma = min(1.0, max(0.4, math.log(TARGET_BRIGHTNESS) / math.log(mean)))
        lut = np.array([((i / 255.0) ** gamma) * 255 for i in range(256)], dtype=np.uint8)
        lightness = cv2.LUT(lightness, lut)

    return cv2.cvtColor(cv2.merge((lightness, a, b)), cv2.COLOR_LAB2BGR)
