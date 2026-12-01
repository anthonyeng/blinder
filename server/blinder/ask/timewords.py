"""Turn time words in a question into a search window, in English, French and Arabic.

    "now", "in front of me"        -> the latest frames (last 8 s)
    "just passed", "a moment ago"  -> last 30 s
    "earlier", "before"            -> the whole memory (retention window, default 10 min)
    "2 minutes ago"                -> around that moment
    (no time words)                -> last 2 minutes, recent frames preferred

Rules cover the common phrasings. When a question clearly talks about time but no
rule matched ("right before I reached the stairs"), `needs_llm` is True and the
caller may ask Claude Haiku to interpret it.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from datetime import datetime, timedelta
from typing import Literal

from blinder.ask.textnorm import normalize_for_rules
from blinder.config import Language

WindowKind = Literal["now", "just", "earlier", "ago", "default"]


@dataclass(frozen=True)
class TimeWindow:
    kind: WindowKind
    since: datetime
    until: datetime
    # recency half-life in seconds: how fast older frames lose rank inside the window
    half_life: float
    matched: str | None = None
    needs_llm: bool = False


NOW_SECONDS = 8.0
JUST_SECONDS = 30.0
DEFAULT_SECONDS = 120.0

_NUMBERS = {
    # en
    "a": 1,
    "an": 1,
    "one": 1,
    "two": 2,
    "three": 3,
    "four": 4,
    "five": 5,
    "six": 6,
    "seven": 7,
    "eight": 8,
    "nine": 9,
    "ten": 10,
    "fifteen": 15,
    "twenty": 20,
    "thirty": 30,
    "few": 3,
    "couple": 2,
    # fr
    "une": 1,
    "un": 1,
    "deux": 2,
    "trois": 3,
    "quatre": 4,
    "cinq": 5,
    "sept": 7,
    "huit": 8,
    "neuf": 9,
    "dix": 10,
    "quinze": 15,
    "vingt": 20,
    "trente": 30,
    "quelques": 3,
    # ar (normalized)
    "واحده": 1,
    "واحد": 1,
    "اثنين": 2,
    "اثنتين": 2,
    "ثلاث": 3,
    "ثلاثه": 3,
    "اربع": 4,
    "اربعه": 4,
    "خمس": 5,
    "خمسه": 5,
    "عشر": 10,
    "عشره": 10,
    "عشرين": 20,
    "ثلاثين": 30,
    "بضع": 3,
}

_NUM = r"(\d+|[a-zàâçéèêëîïôûùüÿœ]+|[\u0621-\u064a]+)"

_PATTERNS: dict[Language, dict[str, list[str]]] = {
    "en": {
        "ago": [rf"{_NUM}\s+(second|seconds|sec|secs|minute|minutes|min|mins)\s+ago"],
        "now": [
            r"\bright now\b",
            r"\bnow\b",
            r"in front of me",
            r"\bahead of me\b",
            r"\bwhat do you see\b",
            r"\bwhat can you see\b",
            r"\bcurrently\b",
            r"\bat the moment\b",
            r"\bwhere am i\b",
            r"\bthis\b",
        ],
        "just": [
            r"\bjust (passed|walked|went|saw|seen|past|now)\b",
            r"\ba (moment|second|few seconds) ago\b",
            r"\bwe (just )?passed\b",
            r"\bi passed\b",
            r"\brecently\b",
            r"\bthat (sign|door|thing)\b",
        ],
        "earlier": [
            r"\bearlier\b",
            r"\bbefore\b",
            r"\ba while ago\b",
            r"\bpreviously\b",
            r"\bat any point\b",
            r"\bhave you seen\b",
            r"\bdid (i|we) (pass|see)\b",
            r"\bat some point\b",
        ],
    },
    "fr": {
        "ago": [rf"il y a\s+{_NUM}\s+(seconde|secondes|sec|minute|minutes|min)"],
        "now": [
            r"\bmaintenant\b",
            r"\ben ce moment\b",
            r"devant moi",
            r"\bque vois[- ]tu\b",
            r"\bqu'est-ce que tu vois\b",
            r"\bque voyez[- ]vous\b",
            r"\bactuellement\b",
            r"\boù suis-je\b",
            r"\bceci\b",
        ],
        "just": [
            r"\bje viens de\b",
            r"\bon vient de\b",
            r"\bà l'instant\b",
            r"\bil y a un instant\b",
            r"\bil y a quelques secondes\b",
            r"\brécemment\b",
            r"\bce panneau\b",
            r"\bcette porte\b",
        ],
        "earlier": [
            r"\bplus tôt\b",
            r"\btout à l'heure\b",
            r"\bavant\b",
            r"\bauparavant\b",
            r"\bprécédemment\b",
            r"\bas-tu vu\b",
            r"\bavez-vous vu\b",
            r"\best-ce que j'ai (passé|vu)\b",
        ],
    },
    "ar": {
        "ago": [rf"قبل\s+{_NUM}?\s*(ثانيه|ثواني|ثوان|ثانيتين|دقيقه|دقائق|دقيقتين)"],
        "now": [
            r"الان",
            r"امامي",
            r"حاليا",
            r"ماذا تري",
            r"ماذا ترى",
            r"ما الذي امامي",
            r"اين انا",
            r"في هذه اللحظه",
        ],
        "just": [
            r"للتو",
            r"قبل قليل",
            r"منذ قليل",
            r"قبل لحظه",
            r"مررت",
            r"مررنا",
            r"تلك اللافته",
            r"ذلك الباب",
        ],
        "earlier": [r"سابقا", r"في وقت سابق", r"من قبل", r"قبل فتره", r"هل رايت", r"هل مررت", r"في اي وقت"],
    },
}

# Time ADVERBS ("just", "earlier", "للتو", "سابقًا", "plus tôt") say when; verbs and demonstratives
# ("I passed", "مررت", "that sign") only hint at it. An adverb anywhere in the question beats a hint,
# so "هل مررت بجانب حافلة سابقًا؟" (did I pass a bus EARLIER?) is "earlier", not "just".
_HINTS: dict[Language, set[str]] = {
    "en": {
        r"\bwe (just )?passed\b",
        r"\bi passed\b",
        r"\bthat (sign|door|thing)\b",
        r"\bhave you seen\b",
        r"\bdid (i|we) (pass|see)\b",
    },
    "fr": {
        r"\bce panneau\b",
        r"\bcette porte\b",
        r"\bas-tu vu\b",
        r"\bavez-vous vu\b",
        r"\best-ce que j'ai (passé|vu)\b",
    },
    "ar": {r"مررت", r"مررنا", r"تلك اللافته", r"ذلك الباب", r"هل رايت", r"هل مررت"},
}

# words that show the question is about time even when no rule matched
_TIME_HINTS = re.compile(
    r"\b(when|ago|after|before|minute|second|hour|while|quand|après|heure|depuis|lorsque)\b|عندما|بعد|ساعه|حين"
)


def _number(token: str) -> int | None:
    if token.isdigit():
        return int(token)
    return _NUMBERS.get(token)


def parse_time_window(
    question: str, language: Language, now: datetime, retention_seconds: float
) -> TimeWindow:
    text = normalize_for_rules(question)

    # Order matters: an explicit "2 minutes ago" beats a generic "earlier"; "just passed" beats "now".
    # The user's language is tried first, then the others (people mix languages, e.g. in Lebanon).
    for lang in (language, *(lang for lang in ("en", "fr", "ar") if lang != language)):
        rules = _PATTERNS[lang]  # type: ignore[index]
        for pattern in rules["ago"]:
            m = re.search(pattern, text)
            if m:
                unit = m.group(2)
                # Arabic dual forms carry the number: "دقيقتين" = two minutes, "ثانيتين" = two seconds
                default_amount = 2 if unit.endswith("تين") else 1
                amount = _number(m.group(1)) if m.group(1) else default_amount
                if amount is None:
                    continue
                seconds = float(amount) * (60.0 if unit.startswith(("min", "دقي", "دقا")) else 1.0)
                seconds = min(seconds, retention_seconds)
                spread = max(15.0, seconds * 0.5)
                return TimeWindow(
                    "ago",
                    now - timedelta(seconds=min(retention_seconds, seconds + spread)),
                    now - timedelta(seconds=max(0.0, seconds - spread)),
                    half_life=spread,
                    matched=m.group(0),
                )
        hints = _HINTS[lang]  # type: ignore[index]
        # adverbs first ("just" before "earlier"), then hints ("did I pass" before "I passed")
        for kind, adverbs_only in (("just", True), ("earlier", True), ("earlier", False), ("just", False)):
            seconds, half_life = (JUST_SECONDS, 15.0) if kind == "just" else (retention_seconds, 240.0)
            for pattern in rules[kind]:
                if (pattern in hints) == adverbs_only:
                    continue
                m = re.search(pattern, text)
                if m:
                    return TimeWindow(kind, now - timedelta(seconds=seconds), now, half_life, m.group(0))  # type: ignore[arg-type]
        for pattern in rules["now"]:
            m = re.search(pattern, text)
            if m:
                return TimeWindow("now", now - timedelta(seconds=NOW_SECONDS), now, 4.0, m.group(0))

    needs_llm = bool(_TIME_HINTS.search(text))
    return TimeWindow(
        "default",
        now - timedelta(seconds=min(DEFAULT_SECONDS, retention_seconds)),
        now,
        45.0,
        None,
        needs_llm,
    )


def window_from_seconds(
    kind: WindowKind, seconds_ago_from: float, seconds_ago_to: float, now: datetime, retention_seconds: float
) -> TimeWindow:
    """Build a window from Claude Haiku's interpretation (seconds before now)."""
    start = min(max(seconds_ago_from, seconds_ago_to), retention_seconds)
    end = max(0.0, min(seconds_ago_from, seconds_ago_to))
    return TimeWindow(
        kind, now - timedelta(seconds=start), now - timedelta(seconds=end), max(10.0, (start - end) / 2)
    )
