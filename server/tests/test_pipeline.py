"""POST /api/ask logic end to end, with fake Claude / ElevenLabs / SigLIP and a real database."""

from __future__ import annotations

import uuid
from typing import Any

import pytest
from sqlalchemy import select

from blinder.ask.llm import LLMUnavailable
from blinder.ask.pipeline import AskRequest
from blinder.db.models import PersonProfile, Question
from blinder.i18n import phrase
from tests.conftest import TEST_ACCOUNT

pytestmark = pytest.mark.integration


async def ask(services: Any, question: str, **kw: Any) -> list[dict[str, Any]]:
    """Ask as the test account (whose camera `make_frame` fills) unless `user_id` says otherwise."""
    kw.setdefault("user_id", TEST_ACCOUNT)
    return [event async for event in services.pipeline.run(AskRequest(question=question, **kw))]


def texts(events: list[dict[str, Any]]) -> list[str]:
    return [e["text"] for e in events if e["type"] in ("text", "error")]


async def stored(services: Any, question_id: str) -> Question:
    async with services.db.session() as s:
        return (await s.execute(select(Question).where(Question.id == uuid.UUID(question_id)))).scalar_one()


async def test_nothing_seen_yet_without_calling_claude(services: Any, fake_llm: Any) -> None:
    events = await ask(services, "What's in front of me?", language="en")
    meta = events[0]
    assert meta["type"] == "meta" and meta["said_not_sure"] and meta["model"] is None
    assert texts(events) == [phrase("nothing_seen_yet", "en")]
    assert any(e["type"] == "audio" for e in events)  # cached phrase audio
    assert events[-1]["type"] == "done"
    assert fake_llm.calls == []


async def test_describe_now_streams_text_then_audio(services: Any, make_frame: Any, fake_llm: Any) -> None:
    await make_frame(
        seconds_ago=2, objects=[{"label": "door", "confidence": 0.9, "box": [0.3, 0.1, 0.7, 0.9]}]
    )
    events = await ask(services, "What's in front of me?", language="en")
    meta = events[0]
    assert not meta["said_not_sure"] and meta["model"] == "claude-sonnet-5-5" and len(meta["frame_ids"]) == 1
    assert texts(events) == ["A wooden door is ahead of you.", "There is a chair on your left."]
    audio = [e for e in events if e["type"] == "audio"]
    assert [e["seq"] for e in audio] == list(range(len(audio))) and audio[0][
        "format"
    ] == "pcm_s16le_22050_mono"
    done = events[-1]
    assert done["type"] == "done" and done["safety_hits"] == 0
    assert {"parse", "search", "llm_first_token", "first_sentence", "first_audio", "total"} <= set(
        done["latency_ms"]
    )
    q = await stored(services, meta["question_id"])
    assert q.answer == "A wooden door is ahead of you. There is a chair on your left." and not q.said_not_sure
    # Claude got the image and the caption with the detected door
    content = fake_llm.calls[0]["content"]
    assert content[0]["type"] == "image" and "door ahead" in content[1]["text"]


async def test_safe_sentences_are_never_spoken(
    services: Any, make_frame: Any, fake_llm: Any, fake_tts: Any
) -> None:
    await make_frame(seconds_ago=1)
    fake_llm.answer = "A crossing is ahead. It looks safe to cross. A car is parked on the right."
    events = await ask(services, "What's in front of me?", language="en")
    spoken = texts(events)
    assert spoken == ["A crossing is ahead.", "A car is parked on the right."]
    assert all("safe" not in s.lower() for s in fake_tts.spoken)
    assert events[-1]["safety_hits"] == 1
    q = await stored(services, events[0]["question_id"])
    assert "safe" in q.raw_answer and "safe" not in q.answer.lower()


async def test_when_every_sentence_is_unsafe_it_says_not_sure(
    services: Any, make_frame: Any, fake_llm: Any
) -> None:
    await make_frame(seconds_ago=1)
    fake_llm.answer = "Vous pouvez traverser, la voie est libre."
    events = await ask(services, "Qu'est-ce qu'il y a devant moi ?", language="fr")
    assert texts(events) == [phrase("not_sure", "fr")]
    q = await stored(services, events[0]["question_id"])
    assert q.said_not_sure and q.signals["not_sure_by"] == "filter"


async def test_low_confidence_reading_says_not_sure_without_claude(
    services: Any, make_frame: Any, fake_llm: Any
) -> None:
    await make_frame(seconds_ago=5, ocr_text="")  # no text anywhere
    events = await ask(services, "What did that sign say?", language="en")
    assert events[0]["said_not_sure"] and events[0]["confidence"] < 0.45
    assert texts(events) == [phrase("not_sure", "en")]
    assert fake_llm.calls == []


async def test_unseen_object_is_not_sure_in_arabic(services: Any, make_frame: Any, fake_llm: Any) -> None:
    await make_frame(
        seconds_ago=3, label="chair", objects=[{"label": "chair", "confidence": 0.8, "box": [0, 0, 0.2, 0.2]}]
    )
    events = await ask(services, "هل يوجد باب؟", language="ar")
    assert texts(events) == [phrase("not_sure", "ar")]
    assert fake_llm.calls == []


async def test_reading_seen_text_calls_claude(services: Any, make_frame: Any, fake_llm: Any) -> None:
    await make_frame(seconds_ago=12, ocr_text="PHARMACIE\nOuvert 8h-20h", ocr_confidence=0.95)
    fake_llm.answer = "Le panneau indique « Pharmacie, ouvert de 8 h à 20 h »."
    events = await ask(services, "Qu'est-ce que disait le panneau que je viens de passer ?", language="fr")
    assert not events[0]["said_not_sure"] and events[0]["intent"] == "read"
    assert texts(events) == ["Le panneau indique « Pharmacie, ouvert de 8 h à 20 h »."]


async def test_claude_failure_speaks_an_apology(services: Any, make_frame: Any, fake_llm: Any) -> None:
    await make_frame(seconds_ago=1)
    fake_llm.fail = LLMUnavailable("timeout")
    events = await ask(services, "What's in front of me?", language="en")
    errors = [e for e in events if e["type"] == "error"]
    assert errors and errors[0]["text"] == phrase("error", "en")
    q = await stored(services, events[0]["question_id"])
    assert q.error == "timeout"


async def test_tts_failure_hands_over_to_the_phone_voice(
    services: Any, make_frame: Any, fake_tts: Any
) -> None:
    await make_frame(seconds_ago=1)
    fake_tts.fail_after = 1  # first sentence spoken, second fails
    events = await ask(services, "What's in front of me?", language="en")
    handover = [e for e in events if e["type"] == "tts_unavailable"]
    assert handover == [{"type": "tts_unavailable", "from_text_index": 1}]


async def test_audio_false_sends_no_audio(services: Any, make_frame: Any) -> None:
    await make_frame(seconds_ago=1)
    events = await ask(services, "What's in front of me?", language="en", audio=False)
    assert not any(e["type"] == "audio" for e in events) and events[0]["tts"] is False


async def test_repeated_question_escalates_to_the_hard_model(
    services: Any, make_frame: Any, fake_llm: Any
) -> None:
    await make_frame(seconds_ago=1)
    await ask(services, "What's in front of me?", language="en")
    await ask(services, "what's in front of me", language="en")
    assert [c["model"] for c in fake_llm.calls] == ["claude-sonnet-5-5", "claude-opus-5-5"]


async def test_another_account_never_gets_these_frames(services: Any, make_frame: Any, fake_llm: Any) -> None:
    """Hard privacy rule for accounts: answers only ever come from the asker's own camera."""
    from datetime import UTC, datetime

    from blinder.db.models import User

    stranger = uuid.uuid4()
    async with services.db.session() as s:
        s.add(User(id=stranger, email="stranger@blinder.local", plan="free", created_at=datetime.now(UTC)))
    await make_frame(seconds_ago=1, ocr_text="EXIT", ocr_confidence=0.95, label="door")
    events = await ask(services, "What's in front of me?", language="en", user_id=stranger)
    assert events[0]["frame_ids"] == [] and texts(events) == [phrase("nothing_seen_yet", "en")]
    assert fake_llm.calls == []
    saved = await stored(services, events[0]["question_id"])
    assert saved.user_id == stranger


async def test_no_account_means_nothing_to_search(services: Any, make_frame: Any) -> None:
    await make_frame(seconds_ago=1)
    events = await ask(services, "What's in front of me?", language="en", user_id=None)
    assert events[0]["frame_ids"] == [] and events[0]["said_not_sure"]


async def test_language_is_detected_when_missing(services: Any, make_frame: Any) -> None:
    await make_frame(seconds_ago=1)
    events = await ask(services, "ماذا يوجد أمامي؟")
    assert events[0]["language"] == "ar"


async def test_now_never_describes_an_old_view(services: Any, make_frame: Any, fake_llm: Any) -> None:
    await make_frame(seconds_ago=180)  # the camera stopped three minutes ago
    events = await ask(services, "What's in front of me?", language="en")
    assert texts(events) == [phrase("nothing_seen_yet", "en")]
    assert fake_llm.calls == []


async def test_now_widens_to_the_last_30_seconds(services: Any, make_frame: Any, fake_llm: Any) -> None:
    await make_frame(seconds_ago=20)  # a short pause in the stream
    events = await ask(services, "What's in front of me?", language="en")
    assert not events[0]["said_not_sure"] and len(fake_llm.calls) == 1


async def test_family_survey_reaches_claude_and_not_the_system_prompt(
    services: Any, make_frame: Any, fake_llm: Any
) -> None:
    async with services.db.session() as s:
        s.add(
            PersonProfile(
                person_user_id=TEST_ACCOUNT,
                vision="no_light",
                mobility_aid="white_cane",
                detail_level="short",
                priorities=["doors", "stairs"],
                usual_places=[{"name": "Hamra pharmacy"}],
            )
        )
        await s.commit()
    door = [{"label": "door", "confidence": 0.9, "box": [0.3, 0.1, 0.7, 0.9]}]
    await make_frame(seconds_ago=2, label="door", objects=door)
    await ask(services, "What's in front of me?", language="en")
    sent = [part["text"] for part in fake_llm.calls[0]["content"] if part["type"] == "text"]
    note = next(text for text in sent if text.startswith("About the person asking"))
    assert "white cane" in note and "Hamra pharmacy" in note
    assert "doors and entrances, stairs and steps" in note
    assert sent[-1].startswith("Answer in English.")  # the question stays last


async def test_no_survey_means_no_profile_note(services: Any, make_frame: Any, fake_llm: Any) -> None:
    door = [{"label": "door", "confidence": 0.9, "box": [0.3, 0.1, 0.7, 0.9]}]
    await make_frame(seconds_ago=2, label="door", objects=door)
    await ask(services, "What's in front of me?", language="en")
    sent = [part["text"] for part in fake_llm.calls[0]["content"] if part["type"] == "text"]
    assert not any(text.startswith("About the person asking") for text in sent)
