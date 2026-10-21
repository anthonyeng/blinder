"""Fixed spoken phrases (shared/phrases.json) and a small rule-based language detector."""

from __future__ import annotations

import json
import re
from functools import lru_cache
from typing import cast

from blinder.config import LANGUAGES, SHARED_DIR, Language


@lru_cache(maxsize=1)
def _phrases() -> dict[str, dict[str, str]]:
    data = json.loads((SHARED_DIR / "phrases.json").read_text(encoding="utf-8"))
    return {k: v for k, v in data.items() if not k.startswith("_")}


def phrase(key: str, language: Language) -> str:
    """A fixed sentence in the given language, e.g. phrase("not_sure", "fr")."""
    return _phrases()[key][language]


def all_phrases() -> dict[str, dict[str, str]]:
    return _phrases()


_ARABIC = re.compile(r"[\u0600-\u06ff\u0750-\u077f\u08a0-\u08ff\ufb50-\ufdff\ufe70-\ufeff]")
_LETTER = re.compile(r"[^\W\d_]", re.UNICODE)
_FRENCH_ACCENTS = re.compile(r"[éèêëàâçùûüôîïœæ]")
_WORD = re.compile(r"[a-zàâçéèêëîïôûùüÿœæ']+")

_FR_WORDS = {
    "le",
    "la",
    "les",
    "un",
    "une",
    "des",
    "du",
    "de",
    "est",
    "que",
    "qu",
    "quoi",
    "quel",
    "quelle",
    "devant",
    "moi",
    "je",
    "vous",
    "tu",
    "ce",
    "cette",
    "il",
    "elle",
    "y",
    "porte",
    "panneau",
    "dit",
    "où",
    "ou",
    "vois",
    "voyez",
    "suis",
    "viens",
    "passer",
    "passé",
    "écrit",
    "sur",
    "dans",
    "avant",
    "plus",
    "tôt",
    "maintenant",
    "qui",
    "comment",
    "combien",
    "rien",
    "tout",
    "mon",
    "ma",
    "mes",
    "c",
    "ça",
    "était",
    "avez",
    "as",
    "pas",
}
_EN_WORDS = {
    "the",
    "a",
    "an",
    "is",
    "are",
    "was",
    "what",
    "whats",
    "what's",
    "did",
    "do",
    "does",
    "in",
    "front",
    "of",
    "me",
    "you",
    "see",
    "say",
    "said",
    "that",
    "this",
    "there",
    "sign",
    "door",
    "just",
    "passed",
    "where",
    "which",
    "how",
    "many",
    "any",
    "my",
    "i",
    "it",
    "it's",
    "on",
    "at",
    "to",
    "read",
    "written",
    "now",
    "earlier",
    "ahead",
    "left",
    "right",
    "near",
    "can",
    "tell",
}


def detect_language(text: str) -> tuple[Language | None, bool]:
    """Guess en/fr/ar from the text itself.

    Returns (language, confident). `confident` is False when the evidence is thin
    (very short text, or English and French tie); callers may then ask Claude Haiku.
    """
    letters = _LETTER.findall(text)
    if not letters:
        return None, False
    arabic_share = len(_ARABIC.findall(text)) / len(letters)
    if arabic_share >= 0.3:
        return "ar", True

    lowered = text.lower()
    words = _WORD.findall(lowered)
    fr = sum(w in _FR_WORDS for w in words) + 2 * len(_FRENCH_ACCENTS.findall(lowered))
    en = sum(w in _EN_WORDS for w in words)
    if fr == en:
        return ("en" if fr > 0 else None), False
    language: Language = "fr" if fr > en else "en"
    return language, abs(fr - en) >= 2 or len(words) <= 3


def normalize_language(value: str | None) -> Language | None:
    """Accept 'en', 'en-US', 'fr_FR', 'ar-SA', ... and return 'en' | 'fr' | 'ar' (or None)."""
    if not value:
        return None
    code = value.strip().lower().replace("_", "-").split("-")[0]
    return cast(Language, code) if code in LANGUAGES else None


LANGUAGE_NAMES: dict[Language, str] = {"en": "English", "fr": "French", "ar": "Arabic"}
