"""Text normalization shared by the rule-based parts (safe filter, time words, intent)."""

from __future__ import annotations

import re
import unicodedata

_AR_DIACRITICS = re.compile(r"[\u0610-\u061a\u064b-\u065f\u0670\u06d6-\u06ed\u0640]")  # + tatweel
_SPACES = re.compile(r"\s+")


def normalize_arabic(text: str) -> str:
    """Remove diacritics/tatweel and unify letter variants: أ إ آ ٱ -> ا, ة -> ه, ى -> ي."""
    text = _AR_DIACRITICS.sub("", text)
    text = re.sub("[أإآٱ]", "ا", text)
    text = text.replace("ة", "ه").replace("ى", "ي")
    return _SPACES.sub(" ", text)


def normalize_latin(text: str) -> str:
    """Lower-case (casefold), NFC accents, straight apostrophes, single spaces. Accents are KEPT."""
    text = unicodedata.normalize("NFC", text).casefold()
    text = text.replace("’", "'").replace("‘", "'").replace("\u00a0", " ")
    return _SPACES.sub(" ", text).strip()


def normalize_for_rules(text: str) -> str:
    """Both normalizations at once: questions may mix Arabic and Latin script."""
    return normalize_arabic(normalize_latin(text))
