"""Hard rule 1: Blinder never says that something is safe or that the way is clear.

Claude is told this in its instructions, AND every sentence is checked here before
it is spoken. The word lists live in shared/safety_terms.json so the phone (which
can speak text itself when offline) applies exactly the same rule.

Matching:
- English and French: case-insensitive whole words / phrases. French is accent-
  sensitive on purpose: "sur" (= "on") is fine, "sûr" (= "safe"/"sure") is not.
- Arabic: text is normalized first (diacritics and tatweel removed, alef/hamza forms
  -> ا, ة -> ه, ى -> ي), then each word is compared with and without its common
  prefixes (و ف ب ك ل ال ...), so "بأمان", "الآمن" and "وآمنة" are all caught.
- All three languages are checked for every answer, whatever language it is in.
"""

from __future__ import annotations

import json
import re
import unicodedata
from dataclasses import dataclass
from functools import lru_cache

from blinder.ask.textnorm import normalize_arabic
from blinder.ask.textnorm import normalize_latin as _normalize_latin
from blinder.config import SHARED_DIR

_AR_WORD = re.compile(r"[\u0621-\u064a\u0660-\u0669\u0671-\u06d3]+")


def _term_pattern(term: str) -> str:
    # whole word/phrase; spaces inside a phrase match any whitespace. A hyphen counts as a
    # word boundary, so compounds like "safe-ish" or "safe-looking" are caught too.
    body = r"\s+".join(re.escape(part) for part in term.split())
    return rf"(?<!\w){body}(?!\w)"


@dataclass(frozen=True)
class SafetyVerdict:
    blocked: bool
    matches: tuple[str, ...] = ()


class SafetyFilter:
    def __init__(self, terms: dict[str, object]) -> None:
        latin_terms: list[str] = []
        for lang in ("en", "fr"):
            section = terms[lang]
            assert isinstance(section, dict)
            latin_terms += [_normalize_latin(t) for t in section.get("words", [])]
            latin_terms += [_normalize_latin(t) for t in section.get("phrases", [])]
        # longest first so "sans danger" is reported rather than a shorter overlap
        latin_terms = sorted(set(latin_terms), key=len, reverse=True)
        self._latin = re.compile("|".join(f"({_term_pattern(t)})" for t in latin_terms))

        ar = terms["ar"]
        assert isinstance(ar, dict)
        self._ar_stems = {normalize_arabic(s) for s in ar["stems"]}
        self._ar_prefixes = sorted({normalize_arabic(p) for p in ar["prefixes"]}, key=len, reverse=True)
        ar_phrases = sorted({normalize_arabic(p) for p in ar["phrases"]}, key=len, reverse=True)
        self._ar_phrases = re.compile(
            "|".join(
                rf"(?<![\u0621-\u064a]){re.escape(p).replace(chr(92) + ' ', r'\s+')}(?![\u0621-\u064a])"
                for p in ar_phrases
            )
        )

    def _arabic_word_matches(self, word: str) -> bool:
        if word in self._ar_stems:
            return True
        # strip one prefix, then possibly the article "ال" that follows it (و + ال + امن)
        for prefix in self._ar_prefixes:
            if word.startswith(prefix) and len(word) - len(prefix) >= 3:
                rest = word[len(prefix) :]
                if rest in self._ar_stems:
                    return True
                if rest.startswith("ال") and rest[2:] in self._ar_stems:
                    return True
        return False

    def check(self, text: str) -> SafetyVerdict:
        matches: list[str] = []
        latin = _normalize_latin(text)
        matches += [m.group(0) for m in self._latin.finditer(latin)]

        arabic = normalize_arabic(unicodedata.normalize("NFC", text))
        matches += [m.group(0) for m in self._ar_phrases.finditer(arabic)]
        matches += [w for w in _AR_WORD.findall(arabic) if self._arabic_word_matches(w)]
        return SafetyVerdict(bool(matches), tuple(matches))

    def is_blocked(self, text: str) -> bool:
        return self.check(text).blocked


@lru_cache(maxsize=1)
def default_filter() -> SafetyFilter:
    terms = json.loads((SHARED_DIR / "safety_terms.json").read_text(encoding="utf-8"))
    return SafetyFilter(terms)
