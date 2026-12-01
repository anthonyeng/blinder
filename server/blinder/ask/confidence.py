"""How sure are we that the frames we found actually answer the question?

    confidence = 0.5 * match + 0.3 * evidence + 0.2 * recency        (all parts 0..1)

match     how well the best frame fits the question:
            describe -> image quality (a sharp, well-lit recent frame)
            read     -> does it contain text that matches the subject asked about (or,
                        when no subject is named, any text at all)
            find     -> best of: SigLIP 2 meaning match, detected object, OCR word match
evidence  independent confirmation from the OCR / object detector:
            describe -> 1 (a frame exists)
            read     -> OCR confidence of that text, scaled by how much of it is real words
            find     -> object-detector confidence, or OCR match; SigLIP alone counts half
recency   how recent the best frame is inside the asked time window

Below CONFIDENCE_THRESHOLD the server answers "I'm not sure" WITHOUT calling Claude.
The threshold is calibrated on the test set (tests/report/results.md).
"""

from __future__ import annotations

import re
from dataclasses import asdict, dataclass
from typing import Any

from blinder.ask.intent import Intent

W_MATCH, W_EVIDENCE, W_RECENCY = 0.5, 0.3, 0.2

_WORD = re.compile(r"[^\W\d_]{3,}")  # 3+ letters in a row, any script (Latin or Arabic)
# Arabic writes no short vowels, so the same word has about 1.5x fewer letters: "مطعم" (4) is
# "restaurant" (10), "مخرج" (4) is "exit". Each Arabic letter counts 1.5.
_ARABIC_LETTER_WEIGHT = 1.5
# Text size on screen: the width of one character as a share of the frame width. A sign you walk
# past is written big (0.03+); text on a poster, a product or a far shop front is small (< 0.015).
SIGN_CHAR_WIDTH = (0.01, 0.03)


def text_quality(ocr_text: str, ocr_confidence: float | None) -> float:
    """How much REAL writing a frame holds, 0..1: OCR confidence x amount of real words.

    OCR on busy scenes returns fragments ("K / N / C", "1") that are not signs. Counting the
    letters that sit in words of 3+ letters (6 such letters = a full score) keeps "PHARMACY"
    at full strength and pushes fragments towards 0.
    """
    letters = sum(
        len(word) * (_ARABIC_LETTER_WEIGHT if "\u0600" <= word[0] <= "\u06ff" else 1.0)
        for word in _WORD.findall(ocr_text)
    )
    return round(min(1.0, letters / 6) * float(ocr_confidence or 0.0), 4)


def text_prominence(ocr_lines: list[dict[str, Any]]) -> float:
    """How big the biggest clearly read line is, 0..1 (1 = sign-sized writing).

    Measured as the line's width per character, which does not grow when the text is slanted
    (a box's height does). Lines under 3 characters or read with low confidence do not count.
    """
    low, high = SIGN_CHAR_WIDTH
    best = 0.0
    for line in ocr_lines:
        text = str(line.get("text", "")).replace(" ", "")
        box = line.get("box") or [0, 0, 0, 0]
        if len(text) < 3 or float(line.get("confidence", 0.0)) < 0.6:
            continue
        char_width = max(0.0, float(box[2]) - float(box[0])) / len(text)
        best = max(best, min(1.0, max(0.0, (char_width - low) / (high - low))))
    return round(best, 4)


@dataclass(frozen=True)
class FrameSignals:
    """Per-frame retrieval signals, all 0..1."""

    semantic: float  # SigLIP 2 probability that the frame matches the query text
    text_match: float  # OCR text matches the question's words (full-text search / trigram)
    object_match: float  # confidence of a detected object the user asked about
    has_text: bool
    ocr_confidence: float
    text_quality: float  # real words x OCR confidence (see text_quality())
    quality: float  # sharpness/exposure
    recency: float
    # SigLIP 2 match relative to the best frame in the window (1 = the best one). The absolute
    # probability is tiny for most real photos, but which frames match BEST is reliable.
    semantic_rank: float = 0.0
    text_prominence: float = 0.0  # sign-sized writing (see text_prominence())


@dataclass(frozen=True)
class Confidence:
    value: float
    match: float
    evidence: float
    recency: float

    def as_dict(self) -> dict[str, float]:
        return {k: round(v, 4) for k, v in asdict(self).items()}


def compute_confidence(intent: Intent, best: FrameSignals | None, needs_subject: bool = False) -> Confidence:
    """`needs_subject`: a read question that names what the text is about ("the pharmacy sign")."""
    if best is None:
        return Confidence(0.0, 0.0, 0.0, 0.0)

    if intent == "describe":
        match = best.quality
        evidence = 1.0
    elif intent == "read" and needs_subject:
        match = best.text_match
        evidence = best.ocr_confidence if best.text_match > 0 else 0.0
    elif intent == "read":
        match = max(best.text_match, min(1.0, best.text_quality / 0.6))  # a clear real word is a match
        evidence = best.text_quality
    else:  # find
        match = max(best.semantic, best.object_match, best.text_match)
        evidence = max(best.object_match, best.text_match * (best.ocr_confidence or 0.5), 0.5 * best.semantic)

    value = W_MATCH * match + W_EVIDENCE * evidence + W_RECENCY * best.recency
    return Confidence(round(min(1.0, value), 4), match, evidence, best.recency)
