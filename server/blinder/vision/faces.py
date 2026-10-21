"""Server-side face blur: a second guard after the phone's own blur (hard rule 4).

Uses the YuNet face DETECTOR (boxes only). There is no face recognition anywhere in
Blinder: we never compute face embeddings or compare faces, we only hide them.
"""

from __future__ import annotations

from pathlib import Path

import cv2

from blinder.vision.quality import Image

YUNET_PATH = Path(__file__).resolve().parents[1] / "assets" / "face_detection_yunet_2023mar.onnx"
DETECT_WIDTH = 640


class FaceBlurrer:
    def __init__(self, model_path: Path = YUNET_PATH, score_threshold: float = 0.6) -> None:
        self._detector = cv2.FaceDetectorYN.create(
            str(model_path), "", (320, 320), score_threshold, 0.3, 5000
        )

    def detect(self, bgr: Image) -> list[tuple[int, int, int, int]]:
        """Face boxes (x, y, w, h) in full-image pixels."""
        h, w = bgr.shape[:2]
        scale = min(1.0, DETECT_WIDTH / w)
        small = cv2.resize(bgr, (round(w * scale), round(h * scale))) if scale < 1.0 else bgr
        self._detector.setInputSize((small.shape[1], small.shape[0]))
        _, faces = self._detector.detect(small)
        if faces is None:
            return []
        boxes = []
        for face in faces:
            x, y, bw, bh = (float(v) / scale for v in face[:4])
            boxes.append((int(x), int(y), int(bw), int(bh)))
        return boxes

    def blur(self, bgr: Image) -> tuple[Image, int]:
        """Return a copy with every detected face hidden, and how many there were.

        Each face (plus 30% around it, for hair/ears/chin) is averaged down to 6x6 blocks and
        then blurred with a kernel half the region's size: no eyes, mouth or outline survive,
        and the face detector itself can no longer find a face there (tested in test_models.py).
        """
        boxes = self.detect(bgr)
        if not boxes:
            return bgr, 0
        out = bgr.copy()
        h, w = out.shape[:2]
        for x, y, bw, bh in boxes:
            pad_x, pad_y = int(bw * 0.3), int(bh * 0.3)
            x1, y1 = max(0, x - pad_x), max(0, y - pad_y)
            x2, y2 = min(w, x + bw + pad_x), min(h, y + bh + pad_y)
            if x2 <= x1 or y2 <= y1:
                continue
            region = out[y1:y2, x1:x2]
            # INTER_AREA averages every pixel (INTER_LINEAR would sample a few and keep features)
            tiny = cv2.resize(region, (6, 6), interpolation=cv2.INTER_AREA)
            blocks = cv2.resize(tiny, (x2 - x1, y2 - y1), interpolation=cv2.INTER_NEAREST)
            k = max(3, (min(x2 - x1, y2 - y1) // 2) | 1)  # odd kernel, half the region
            out[y1:y2, x1:x2] = cv2.GaussianBlur(blocks, (k, k), 0)
        return out, len(boxes)
