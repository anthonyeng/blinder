"""OCR with PaddleOCR (PP-OCRv5), for English, French and Arabic.

Text is DETECTED once per frame, then each text box is READ by two recognizers:
the Latin-script model (English + French) and the Arabic model. For every box we keep
the reading with the higher confidence, so a frame with both "PHARMACIE" and
"صيدلية" gets both right without knowing the language in advance.

Both models read every box. The Latin model is often confident about the part of a mixed
box it can read: on a "غرفة 305" sign it returns "305" at 0.90 and drops the Arabic word,
while the Arabic model reads "غرفة 305" at 0.99. The second reading costs ~70 ms per frame
in the OCR worker, never in the time to answer a question.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any

import cv2
import numpy as np
import numpy.typing as npt

from blinder.logs import get_logger

log = get_logger(__name__)

DET_MODEL = "PP-OCRv5_mobile_det"
LATIN_REC_MODEL = "latin_PP-OCRv5_mobile_rec"
ARABIC_REC_MODEL = "arabic_PP-OCRv5_mobile_rec"


@dataclass
class OcrLine:
    text: str
    confidence: float
    box: list[float]  # normalized [x1, y1, x2, y2]


@dataclass
class OcrResult:
    lines: list[OcrLine] = field(default_factory=list)

    @property
    def text(self) -> str:
        return "\n".join(line.text for line in self.lines)

    @property
    def confidence(self) -> float | None:
        if not self.lines:
            return None
        weights = [max(1, len(line.text)) for line in self.lines]
        return round(
            sum(line.confidence * w for line, w in zip(self.lines, weights, strict=True)) / sum(weights), 4
        )

    def as_json(self) -> list[dict[str, Any]]:
        return [
            {"text": line.text, "confidence": round(line.confidence, 4), "box": line.box}
            for line in self.lines
        ]


def crop_quad(image: npt.NDArray[np.uint8], quad: npt.NDArray[np.float32]) -> npt.NDArray[np.uint8]:
    """Cut a (possibly rotated) text box out of the image and straighten it."""
    pts = quad.astype(np.float32)
    width = int(max(np.linalg.norm(pts[0] - pts[1]), np.linalg.norm(pts[2] - pts[3])))
    height = int(max(np.linalg.norm(pts[0] - pts[3]), np.linalg.norm(pts[1] - pts[2])))
    width, height = max(width, 1), max(height, 1)
    target = np.array([[0, 0], [width, 0], [width, height], [0, height]], dtype=np.float32)
    matrix = cv2.getPerspectiveTransform(pts, target)
    crop = cv2.warpPerspective(
        image, matrix, (width, height), borderMode=cv2.BORDER_REPLICATE, flags=cv2.INTER_CUBIC
    )
    if height / width >= 1.5:  # vertical text: rotate so the recognizer reads it left to right
        crop = np.rot90(crop)
    return np.ascontiguousarray(crop)


def _reading_order(lines: list[OcrLine]) -> list[OcrLine]:
    """Top to bottom; on the same row, left to right (Arabic rows right to left)."""
    if not lines:
        return lines
    heights = sorted(line.box[3] - line.box[1] for line in lines)
    row = max(heights[len(heights) // 2] * 0.6, 1e-3)

    def key(line: OcrLine) -> tuple[int, float]:
        is_arabic = any("\u0600" <= ch <= "\u06ff" for ch in line.text)
        x = -line.box[2] if is_arabic else line.box[0]
        return int(((line.box[1] + line.box[3]) / 2) / row), x

    return sorted(lines, key=key)


class OcrEngine:
    def __init__(self, min_confidence: float = 0.5) -> None:
        from paddleocr import TextDetection, TextRecognition

        self.min_confidence = min_confidence
        self.detector = TextDetection(model_name=DET_MODEL)
        self.latin = TextRecognition(model_name=LATIN_REC_MODEL)
        self.arabic = TextRecognition(model_name=ARABIC_REC_MODEL)

    @staticmethod
    def _read(recognizer: Any, crops: list[npt.NDArray[np.uint8]]) -> list[tuple[str, float]]:
        if not crops:
            return []
        out = []
        for res in recognizer.predict(crops, batch_size=8):
            out.append((str(res["rec_text"]).strip(), float(res["rec_score"])))
        return out

    def read(self, bgr: npt.NDArray[np.uint8]) -> OcrResult:
        h, w = bgr.shape[:2]
        detections = list(self.detector.predict(bgr, batch_size=1))
        if not detections:
            return OcrResult()
        polys = [np.array(p, dtype=np.float32) for p in detections[0]["dt_polys"]]
        if not polys:
            return OcrResult()
        crops = [crop_quad(bgr, p) for p in polys]

        latin = self._read(self.latin, crops)
        arabic = self._read(self.arabic, crops)

        lines: list[OcrLine] = []
        for i, poly in enumerate(polys):
            text, score = latin[i]
            if arabic[i][1] > score:
                text, score = arabic[i]
            if not text or score < self.min_confidence:
                continue
            xs, ys = poly[:, 0], poly[:, 1]
            box = [
                round(float(xs.min()) / w, 4),
                round(float(ys.min()) / h, 4),
                round(float(xs.max()) / w, 4),
                round(float(ys.max()) / h, 4),
            ]
            lines.append(OcrLine(text, score, box))
        return OcrResult(_reading_order(lines))
