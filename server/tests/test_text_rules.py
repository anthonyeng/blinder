"""Sentence splitting, time words, intent and language detection (EN / FR / AR)."""

from __future__ import annotations

from datetime import UTC, datetime, timedelta

import pytest

from blinder.ask.intent import analyze_question
from blinder.ask.sentences import SentenceSplitter, split_all
from blinder.ask.timewords import parse_time_window
from blinder.i18n import detect_language, normalize_language

NOW = datetime(2026, 10, 21, 12, 0, 0, tzinfo=UTC)
RETENTION = 600.0


# ---------------------------------------------------------------- sentences
def test_sentences_stream_in_pieces() -> None:
    splitter = SentenceSplitter()
    out: list[str] = []
    for piece in ["A door is ", "ahead. There is a ", "chair on the left", ". It is red"]:
        out += splitter.feed(piece)
    assert out == ["A door is ahead.", "There is a chair on the left."]
    assert splitter.flush() == ["It is red"]


def test_sentences_keep_abbreviations_and_decimals() -> None:
    assert split_all("Dr. Smith's office is 3.5 m ahead. Next to it is M. Dupont's door.") == [
        "Dr. Smith's office is 3.5 m ahead.",
        "Next to it is M. Dupont's door.",
    ]


def test_sentences_arabic_and_french_punctuation() -> None:
    assert split_all("هل ترى الباب؟ نعم، إنه أمامك.") == ["هل ترى الباب؟", "نعم، إنه أمامك."]
    assert split_all("La porte indique « Sortie ». Elle est à droite.") == [
        "La porte indique « Sortie ».",
        "Elle est à droite.",
    ]


def test_sentences_newline_ends_a_sentence() -> None:
    assert split_all("First line\nSecond line") == ["First line", "Second line"]


# ---------------------------------------------------------------- time words
@pytest.mark.parametrize(
    ("question", "language", "kind"),
    [
        ("What's in front of me?", "en", "now"),
        ("What did that sign say?", "en", "just"),
        ("What was written on the door I just passed?", "en", "just"),
        ("Did I pass a pharmacy earlier?", "en", "earlier"),
        ("What did you see 2 minutes ago?", "en", "ago"),
        ("Is there a bench?", "en", "default"),
        ("Qu'est-ce qu'il y a devant moi ?", "fr", "now"),
        ("Qu'est-ce qui était écrit sur la porte que je viens de passer ?", "fr", "just"),
        ("As-tu vu une pharmacie plus tôt ?", "fr", "earlier"),
        ("Qu'as-tu vu il y a 30 secondes ?", "fr", "ago"),
        ("ماذا يوجد أمامي؟", "ar", "now"),
        ("ماذا كانت تقول اللافتة التي مررت بها للتو؟", "ar", "just"),
        ("هل رأيت صيدلية سابقًا؟", "ar", "earlier"),
        ("ماذا رأيت قبل دقيقتين؟", "ar", "ago"),
    ],
)
def test_time_windows(question: str, language: str, kind: str) -> None:
    window = parse_time_window(question, language, NOW, RETENTION)  # type: ignore[arg-type]
    assert window.kind == kind, window


def test_time_window_sizes() -> None:
    now = parse_time_window("What's in front of me?", "en", NOW, RETENTION)
    assert now.until - now.since == timedelta(seconds=8)
    just = parse_time_window("the door I just passed", "en", NOW, RETENTION)
    assert just.until - just.since == timedelta(seconds=30)
    earlier = parse_time_window("earlier", "en", NOW, RETENTION)
    assert earlier.until - earlier.since == timedelta(seconds=RETENTION)


def test_minutes_ago_is_centered_on_that_moment() -> None:
    window = parse_time_window("what did you see two minutes ago", "en", NOW, RETENTION)
    center = window.since + (window.until - window.since) / 2
    assert abs((NOW - center).total_seconds() - 120) < 1


def test_arabic_dual_means_two() -> None:
    window = parse_time_window("قبل دقيقتين", "ar", NOW, RETENTION)
    center = window.since + (window.until - window.since) / 2
    assert abs((NOW - center).total_seconds() - 120) < 1


def test_unparsed_time_talk_asks_for_help() -> None:
    window = parse_time_window(
        "What was on the wall when I turned around after the stairs?", "en", NOW, RETENTION
    )
    assert window.kind == "default" and window.needs_llm


def test_window_never_exceeds_retention() -> None:
    window = parse_time_window("what did you see 30 minutes ago", "en", NOW, RETENTION)
    assert NOW - window.since <= timedelta(seconds=RETENTION)


# ---------------------------------------------------------------- intent
@pytest.mark.parametrize(
    ("question", "intent", "targets"),
    [
        ("What's in front of me?", "describe", []),
        ("What did that sign say?", "read", []),
        ("Read the label for me", "read", []),
        ("Is there a door?", "find", ["door"]),
        ("Did I pass a pharmacy?", "find", []),
        ("Where is the chair?", "find", ["chair"]),
        ("Qu'est-ce qu'il y a devant moi ?", "describe", []),
        ("Qu'est-ce qui est écrit sur le panneau ?", "read", []),
        ("Y a-t-il une porte ?", "find", ["door"]),
        ("ماذا يوجد أمامي؟", "describe", []),
        ("ماذا كان مكتوبًا على اللافتة؟", "read", []),
        ("هل يوجد باب؟", "find", ["door"]),
        ("هل هناك سيارة؟", "find", ["car"]),
    ],
)
def test_intent(question: str, intent: str, targets: list[str]) -> None:
    analysis = analyze_question(question)
    assert analysis.intent == intent, analysis
    assert analysis.targets == targets


def test_find_keywords_feed_the_ocr_search() -> None:
    analysis = analyze_question("Did I pass a pharmacy?")
    assert "pharmacy" in analysis.keywords
    assert analysis.query_text and "pharmacy" in analysis.query_text


def test_read_with_subject_keeps_the_subject_not_the_word_sign() -> None:
    analysis = analyze_question("What did the pharmacy sign say?")
    assert analysis.intent == "read"
    assert "pharmacy" in analysis.keywords and "sign" not in analysis.keywords


def test_describe_has_no_semantic_query() -> None:
    assert analyze_question("What do you see?").query_text is None


# ---------------------------------------------------------------- language
@pytest.mark.parametrize(
    ("text", "language"),
    [
        ("What's in front of me?", "en"),
        ("What did that sign say?", "en"),
        ("Qu'est-ce qu'il y a devant moi ?", "fr"),
        ("Est-ce que la porte est ouverte ?", "fr"),
        ("ماذا يوجد أمامي؟", "ar"),
    ],
)
def test_detect_language(text: str, language: str) -> None:
    assert detect_language(text)[0] == language


@pytest.mark.parametrize(
    ("raw", "norm"), [("en-US", "en"), ("fr_FR", "fr"), ("ar-SA", "ar"), ("de", None), (None, None)]
)
def test_normalize_language(raw: str | None, norm: str | None) -> None:
    assert normalize_language(raw) == norm


# ---------------------------------------------------------------- subjects (read questions)
@pytest.mark.parametrize(
    "question",
    [
        "What did that sign say?",
        "What was written on the sign I saw earlier?",
        "What did the sign on the door say?",
        "Qu'est-ce qui était écrit sur le panneau que je viens de passer ?",
        "Qu'est-ce qui était écrit sur le panneau de tout à l'heure ?",
        "ماذا كانت تقول اللافتة التي مررت بها للتو؟",
        "ماذا كان مكتوبًا على اللافتة التي رأيتها سابقًا؟",
    ],
)
def test_generic_read_questions_have_no_subject(question: str) -> None:
    analysis = analyze_question(question)
    assert analysis.intent == "read" and analysis.subject_words == [], analysis


@pytest.mark.parametrize(
    ("question", "subject"),
    [
        ("What did the hospital sign say?", "hospital"),
        ("Qu'est-ce qui était écrit sur le panneau hôpital ?", "hôpital"),
        ("ماذا كان مكتوبًا على لافتة المستشفى؟", "مستشفي"),
    ],
)
def test_named_subject_must_match_the_ocr_text(question: str, subject: str) -> None:
    assert subject in analyze_question(question).subject_words


@pytest.mark.parametrize(
    ("question", "target"),
    [
        ("Did I pass a door earlier?", "door"),
        ("Est-ce que j'ai passé une porte plus tôt ?", "door"),
        ("هل مررت بجانب باب سابقًا؟", "door"),
        ("Is there an elephant anywhere?", None),
        ("Y a-t-il un éléphant quelque part ?", None),
        ("هل يوجد فيل في أي مكان؟", None),
    ],
)
def test_find_questions(question: str, target: str | None) -> None:
    analysis = analyze_question(question)
    assert analysis.intent == "find", analysis
    assert (target in analysis.targets) if target else analysis.keywords, analysis
