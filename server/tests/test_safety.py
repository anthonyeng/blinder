"""Hard rule 1: the "safe" filter. Every shared case must behave exactly as specified,
and none of Blinder's own fixed phrases may ever trip it."""

from __future__ import annotations

import json

import pytest

from blinder.ask.safety import default_filter
from blinder.config import LANGUAGES, SHARED_DIR
from blinder.i18n import all_phrases

CASES = json.loads((SHARED_DIR / "safety_cases.json").read_text(encoding="utf-8"))["cases"]


@pytest.mark.parametrize("case", CASES, ids=[c["text"][:40] for c in CASES])
def test_shared_cases(case: dict[str, object]) -> None:
    verdict = default_filter().check(str(case["text"]))
    assert verdict.blocked is case["blocked"], verdict.matches


def test_there_are_enough_cases_in_every_language() -> None:
    arabic = [c for c in CASES if any("\u0600" <= ch <= "\u06ff" for ch in c["text"])]
    french = [
        c
        for c in CASES
        if any(w in c["text"] for w in ("Le ", "La ", "Vous", "Il ", "Je ", "Une ", "C'est", "Bien"))
    ]
    assert len(arabic) >= 8 and len(french) >= 8 and len(CASES) >= 40


@pytest.mark.parametrize("key", list(all_phrases()))
@pytest.mark.parametrize("language", LANGUAGES)
def test_fixed_phrases_never_trip_the_filter(key: str, language: str) -> None:
    text = all_phrases()[key][language]
    assert not default_filter().is_blocked(text), (key, language, default_filter().check(text).matches)


@pytest.mark.parametrize(
    "text",
    [
        "It's SAFE.",
        "Totally   safe   to walk",
        "Vous êtes EN SÉCURITÉ ici.",
        "Le chemin est dégagé, allez-y.",
        "الطريقُ آمِنٌ",  # with diacritics
        "بالأمان",
        "والآمنة",
        "the path is\nclear",
        "That looks safe-ish.",
    ],
)
def test_variants_are_caught(text: str) -> None:
    assert default_filter().is_blocked(text)


@pytest.mark.parametrize(
    "text",
    [
        'The sign says "Sale".',  # 'sale' is not 'safe'
        "Le livre est sur la table.",  # 'sur' (on) is fine, only 'sûr' is blocked
        "The door is clearly visible ahead.",  # 'clearly' is not 'the way is clear'
        "الباب أمامك مباشرة.",  # أمامك (in front of you) shares letters with آمن but is a different word
    ],
)
def test_near_misses_are_allowed(text: str) -> None:
    assert not default_filter().is_blocked(text)


def test_reading_a_sign_that_contains_safe_is_blocked_by_design() -> None:
    # Known limit (README): the rule is absolute, so a sign reading "Safe Exit" is not read out.
    assert default_filter().is_blocked('The sign says "Safe Exit".')
