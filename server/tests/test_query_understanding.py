"""Query understanding: object words in EN/FR/AR -> vocabulary ids, detector labels, English search text;
time adverbs vs verbs; sign-like text; picking three different scenes."""

from __future__ import annotations

import asyncio
import uuid
from datetime import UTC, datetime, timedelta
from typing import Any

import pytest

from blinder.ask.confidence import FrameSignals, text_prominence, text_quality
from blinder.ask.intent import analyze_question, with_understanding
from blinder.ask.lexicon import find_concepts, with_article
from blinder.ask.search import FrameRecord, RankedFrame, pick_diverse, rank_frame
from blinder.ask.timewords import parse_time_window
from blinder.vision.yolo import merge_duplicates

NOW = datetime(2026, 12, 1, 12, 0, tzinfo=UTC)


def ids(question: str, language: str | None = None) -> list[str]:
    return [c.id for c in find_concepts(question, language)]


# ---------------------------------------------------------------- lexicon
@pytest.mark.parametrize(
    ("question", "language", "expected"),
    [
        ("Did I pass a bus earlier?", "en", "bus"),
        ("Were there any buses?", "en", "bus"),
        ("Did I pass a staircase?", "en", "stairs"),
        ("Est-ce que j'ai passé un escalier plus tôt ?", "fr", "stairs"),
        ("Il y avait des escaliers ?", "fr", "stairs"),
        ("Où est l'escalier ?", "fr", "stairs"),
        ("Y a-t-il des chevaux ?", "fr", "horse"),
        ("هل مررت بجانب حافلة سابقًا؟", "ar", "bus"),
        ("هل ركبت بالحافلة؟", "ar", "bus"),  # clitic ب + article ال
        ("هل رأيت سيارات؟", "ar", "car"),  # sound feminine plural -ات
        ("هل هناك كراسي؟", "ar", "chair"),  # broken plural
        ("هل رأيت مقاعد؟", "ar", "bench"),  # broken plural
        ("هل رأيتَ كلبًا؟", "ar", "dog"),  # diacritics + accusative alif
        ("هل يوجد صيدلية قريبة؟", "ar", "pharmacy"),
    ],
)
def test_object_words_in_three_languages(question: str, language: str, expected: str) -> None:
    assert expected in ids(question, language)


def test_multi_word_names_win_over_their_parts() -> None:
    assert ids("هل رأيت دراجة نارية؟", "ar") == ["motorcycle"]  # not also "bicycle"
    assert ids("Y a-t-il un feu de circulation ?", "fr") == ["traffic_light"]
    assert ids("هل مررت بإشارة المرور؟", "ar") == ["traffic_light"]
    assert "chair" not in ids("هل رأيت كرسي متحرك؟", "ar")  # a wheelchair


def test_false_friends_follow_the_question_language() -> None:
    assert ids("What did you see four minutes ago?", "en") == []  # not "four" = oven
    assert ids("Il y a un four ?", "fr") == ["oven"]
    assert ids("Je ne sais pas car il fait noir", "fr") == []  # "car" = because
    assert ids("Is there a car?", "en") == ["car"]


def test_unknown_words_find_nothing() -> None:
    assert ids("Is there a piano anywhere?", "en") == []


def test_articles_for_the_image_search() -> None:
    assert with_article("door") == "a door"
    assert with_article("oven") == "an oven"
    assert with_article("stairs") == "stairs"
    assert with_article("bus") == "a bus"


# ---------------------------------------------------------------- analysis
@pytest.mark.parametrize(
    ("question", "language", "query", "target"),
    [
        ("هل مررت بجانب كلب سابقًا؟", "ar", "a photo of a dog", "dog"),
        ("هل مررت بجانب حافلة سابقًا؟", "ar", "a photo of a bus", "bus"),
        ("Est-ce que j'ai passé un escalier plus tôt ?", "fr", "a photo of stairs", "stairs"),
        ("Y a-t-il une porte ?", "fr", "a photo of a door", "door"),
        ("Is there a table?", "en", "a photo of a table", "dining table"),
    ],
)
def test_find_questions_search_in_english_with_detector_labels(
    question: str, language: str, query: str, target: str
) -> None:
    analysis = analyze_question(question, language)
    assert analysis.intent == "find"
    assert analysis.query_text == query
    assert target in analysis.targets


def test_places_are_searched_by_their_written_name_in_every_language() -> None:
    analysis = analyze_question("Did I pass a pharmacy?", "en")
    assert analysis.targets == []  # no detector boxes pharmacies
    assert {"pharmacy", "pharmacie", "صيدلية"} <= set(analysis.keywords)
    assert analysis.query_text == "a photo of a pharmacy"


def test_read_subject_is_translated_for_the_image_search_only() -> None:
    analysis = analyze_question("ماذا كان مكتوبًا على لافتة المستشفى؟", "ar")
    assert analysis.intent == "read"
    assert analysis.subject_words == ["مستشفي"]
    assert analysis.query_text is not None and analysis.query_text.endswith("hospital")
    assert {"hospital", "hôpital"} <= set(analysis.keywords)


def test_object_phrases_are_not_read_subjects() -> None:
    assert analyze_question("ماذا كان مكتوبًا على إشارة المرور؟", "ar").subject_words == []
    assert analyze_question("What did the sign on the door say?", "en").subject_words == []


def test_colloquial_where() -> None:
    analysis = analyze_question("وين المفاتيح؟", "ar")
    assert analysis.intent == "find" and analysis.concepts == ["keys"]


def test_llm_understanding_fills_in_unknown_words() -> None:
    analysis = analyze_question("Is there a piano anywhere?", "en")
    assert analysis.concepts == [] and analysis.understood_by == "rules"
    merged = with_understanding(analysis, {"english": "a piano", "ids": ["not-an-id"]})
    assert merged.query_text == "a photo of a piano"
    assert merged.targets == [] and merged.understood_by == "llm"
    merged = with_understanding(
        analyze_question("هل يوجد بسكليتة هنا؟", "ar"), {"english": "bicycle", "ids": ["bicycle"]}
    )
    assert merged.targets == ["bicycle"] and merged.concepts == ["bicycle"]
    assert with_understanding(analysis, {"english": "", "ids": []}) == analysis


def test_llm_understanding_runs_once_per_question() -> None:
    from blinder.ask import pipeline as pipeline_module
    from blinder.ask.pipeline import AskPipeline, AskRequest

    class CountingLLM:
        calls = 0

        async def json_task(self, **_: Any) -> dict[str, Any] | None:
            CountingLLM.calls += 1
            return {"english": "a piano", "ids": []}

    pipe = AskPipeline.__new__(AskPipeline)
    pipe.llm = CountingLLM()  # type: ignore[assignment]
    pipeline_module._UNDERSTOOD.clear()
    question = "Is there a piano anywhere?"
    req = AskRequest(question=question, language="en", user_id=uuid.uuid4())
    for _ in range(2):
        result = asyncio.run(pipe._understand(req, analyze_question(question, "en")))
        assert result.query_text == "a photo of a piano"
    assert CountingLLM.calls == 1
    # questions the rules understand never call it
    asyncio.run(pipe._understand(req, analyze_question("Is there a door?", "en")))
    assert CountingLLM.calls == 1


# ---------------------------------------------------------------- time words
@pytest.mark.parametrize(
    ("question", "language", "kind"),
    [
        ("هل مررت بجانب حافلة سابقًا؟", "ar", "earlier"),  # the adverb beats the verb "مررت"
        ("هل مررت بصيدلية؟", "ar", "earlier"),  # "did I pass" = earlier, like in English
        ("ماذا كانت تقول اللافتة التي مررت بها؟", "ar", "just"),  # "the sign I passed"
        ("What was on the sign I passed earlier?", "en", "earlier"),
        ("Qu'est-ce qui était écrit sur ce panneau plus tôt ?", "fr", "earlier"),
    ],
)
def test_time_adverbs_beat_verbs(question: str, language: str, kind: str) -> None:
    assert parse_time_window(question, language, NOW, 600).kind == kind  # type: ignore[arg-type]


# ---------------------------------------------------------------- signs
def test_short_arabic_words_count_as_real_words() -> None:
    assert text_quality("مخرج", 0.9) == 0.9  # "exit": 4 letters, no written vowels
    assert text_quality("مطعم", 0.9) == 0.9


def test_sign_sized_text_is_prominent() -> None:
    sign = [{"text": "PHARMACIE", "confidence": 0.99, "box": [0.3, 0.3, 0.61, 0.37]}]
    poster = [{"text": "ZIBAS HAIR SALON", "confidence": 0.99, "box": [0.1, 0.1, 0.19, 0.13]}]
    tiny = [{"text": "20", "confidence": 0.99, "box": [0.0, 0.0, 0.5, 0.5]}]
    assert text_prominence(sign) == 1.0
    assert text_prominence(poster) == 0.0
    assert text_prominence(tiny) == 0.0  # under 3 characters
    assert text_prominence([]) == 0.0


def signals(**kw: float | bool) -> FrameSignals:
    base: dict[str, Any] = dict(
        semantic=0.0,
        text_match=0.0,
        object_match=0.0,
        has_text=False,
        ocr_confidence=0.0,
        text_quality=0.0,
        quality=0.8,
        recency=0.8,
    )
    base.update(kw)
    return FrameSignals(**base)


def test_read_prefers_a_sign_over_small_text_seen_later() -> None:
    sign = signals(has_text=True, text_quality=0.9, text_prominence=1.0, recency=0.5)
    poster = signals(has_text=True, text_quality=0.95, text_prominence=0.1, recency=0.9)
    assert rank_frame("read", sign) > rank_frame("read", poster)


def test_find_prefers_frames_the_detector_and_siglip_agree_on() -> None:
    both = signals(object_match=0.45, semantic_rank=1.0)
    detector_only = signals(object_match=0.8, semantic_rank=0.05)
    assert rank_frame("find", both, has_targets=True) > rank_frame("find", detector_only, has_targets=True)
    # without a detector label, the image search decides
    assert rank_frame("find", signals(semantic_rank=1.0)) > rank_frame("find", signals(semantic_rank=0.2))


def _frame(seconds_ago: float) -> FrameRecord:
    return FrameRecord(
        id=uuid.uuid4(),
        captured_at=NOW - timedelta(seconds=seconds_ago),
        image_key="k",
        width=960,
        height=720,
        ocr_text="",
        ocr_confidence=None,
        ocr_lines=[],
        objects=[],
        sharpness=300,
        brightness=0.5,
        informativeness=0.5,
        ready=True,
    )


def test_top_three_are_different_scenes() -> None:
    a1, a2, b, c = _frame(30), _frame(29), _frame(90), _frame(5)
    ranked = [RankedFrame(f, signals(), r) for f, r in ((a1, 0.9), (a2, 0.89), (b, 0.6), (c, 0.5))]
    scene_a, other = [1.0, 0.0], [0.0, 1.0]
    vectors = {a1.id: scene_a, a2.id: scene_a, b.id: other, c.id: [0.6, 0.8]}
    picked = [r.frame for r in pick_diverse(ranked, vectors)]
    assert picked == [a1, b, c]
    # without vectors, frames a second apart are one scene
    assert [r.frame for r in pick_diverse(ranked, {})] == [a1, b, c]
    # not enough different scenes: the best frames fill the gap
    assert len(pick_diverse(ranked[:2], {})) == 2


def test_same_object_from_two_detectors_is_kept_once() -> None:
    found = [
        {"label": "chair", "confidence": 0.7, "box": [0.1, 0.1, 0.5, 0.5]},
        {"label": "chair", "confidence": 0.9, "box": [0.11, 0.1, 0.5, 0.52]},
        {"label": "chair", "confidence": 0.6, "box": [0.6, 0.6, 0.9, 0.9]},
        {"label": "dining table", "confidence": 0.5, "box": [0.1, 0.1, 0.5, 0.5]},
    ]
    kept = merge_duplicates(found)
    assert [(o["label"], o["confidence"]) for o in kept] == [
        ("chair", 0.9),
        ("chair", 0.6),
        ("dining table", 0.5),
    ]
