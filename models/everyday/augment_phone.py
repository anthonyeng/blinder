"""Handheld-phone-camera augmentations, plugged in where Ultralytics calls Albumentations.

Albumentations is not in the shared env (and would add a second OpenCV), so this small stand-in does the
photometric damage a blind user's phone sees: motion blur from a moving hand, defocus blur, a dim room
(darker gamma + sensor noise) and heavy JPEG. Boxes are unchanged (none of these move pixels).
"""

from __future__ import annotations

import random

import cv2
import numpy as np


class PhoneCameraAug:
    def __init__(self, p: float = 1.0, **_: object) -> None:
        self.p = p
        self.transform = True  # Ultralytics checks this attribute
        self.contains_spatial = False

    def __call__(self, labels: dict) -> dict:
        img = labels["img"]
        if random.random() < 0.25:  # motion blur
            k = random.choice((5, 7, 9, 11, 13))
            kernel = np.zeros((k, k), np.float32)
            kernel[k // 2, :] = 1.0 / k
            m = cv2.getRotationMatrix2D((k / 2 - 0.5, k / 2 - 0.5), random.uniform(0, 180), 1.0)
            kernel = cv2.warpAffine(kernel, m, (k, k))
            kernel /= max(kernel.sum(), 1e-6)
            img = cv2.filter2D(img, -1, kernel)
        elif random.random() < 0.15:  # out of focus
            img = cv2.GaussianBlur(img, (0, 0), random.uniform(0.8, 2.2))
        if random.random() < 0.2:  # dim room: darker gamma plus sensor noise
            gamma = random.uniform(1.4, 2.4)
            lut = (np.linspace(0, 1, 256) ** gamma * 255).astype(np.uint8)
            img = cv2.LUT(img, lut)
            noise = np.random.normal(0, random.uniform(2, 7), img.shape).astype(np.float32)
            img = np.clip(img.astype(np.float32) + noise, 0, 255).astype(np.uint8)
        if random.random() < 0.1:  # heavy JPEG
            ok, enc = cv2.imencode(".jpg", img, [cv2.IMWRITE_JPEG_QUALITY, random.randint(25, 60)])
            if ok:
                img = cv2.imdecode(enc, cv2.IMREAD_COLOR)
        labels["img"] = np.ascontiguousarray(img)
        return labels


def install() -> None:
    import ultralytics.data.augment as aug

    aug.Albumentations = PhoneCameraAug
