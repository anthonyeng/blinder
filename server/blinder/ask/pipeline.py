"""POST /api/ask, end to end.

    question ─► language ─► time window + intent ─► hybrid search ─► confidence
       │                                                               │
       │                       low ◄───────────────────────────────────┤
       │        "I'm not sure" (cached audio, no Claude call)          │ high
       │                                                               ▼
       │       Claude streams ─► sentences ─► "safe" filter ─► text events + ElevenLabs PCM
       ▼
    save question + publish "qa"

Everything is streamed as NDJSON events (docs/API.md), so the phone starts speaking
when the first sentence is ready, not when the whole answer is.
"""

from __future__ import annotations

import asyncio
import base64
import io
import re
import time
import uuid
from collections import OrderedDict
from collections.abc import AsyncIterator
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta
from typing import Any

from PIL import Image
from sqlalchemy import or_, select

from blinder.ask.confidence import Confidence, compute_confidence
from blinder.ask.intent import (
    UNDERSTAND_INSTRUCTION,
    UNDERSTAND_SCHEMA,
    QuestionAnalysis,
    analyze_question,
    with_understanding,
)
from blinder.ask.llm import ClaudeClient, LLMRefused, LLMResult, LLMUnavailable
from blinder.ask.prompt import (
    build_chat_content,
    build_user_content,
    history_messages,
    profile_note,
    system_prompt,
)
from blinder.ask.safety import SafetyFilter
from blinder.ask.search import FrameSearch, RankedFrame, SearchResult
from blinder.ask.sentences import SentenceSplitter
from blinder.ask.textnorm import normalize_for_rules
from blinder.ask.timewords import TimeWindow, parse_time_window, window_from_seconds
from blinder.bus import QA, Bus
from blinder.config import Language, Settings
from blinder.db.models import FeatureFlag, PersonProfile, Question
from blinder.db.session import Database
from blinder.i18n import detect_language, phrase
from blinder.logs import get_logger
from blinder.metrics import ASK_CONFIDENCE, ASK_STEP_SECONDS, ASK_TOTAL, SAFETY_FILTER_HITS
from blinder.storage.images import ImageStore
from blinder.telemetry import span
from blinder.tts.elevenlabs import AUDIO_FORMAT, ElevenLabs

log = get_logger(__name__)

Event = dict[str, Any]
AUDIO_EVENT_BYTES = 16_384  # ~0.37 s of 22.05 kHz 16-bit mono per audio event
# With a voice, a sentence's text waits at most this long for its first audio chunk.
TEXT_WAIT_FOR_AUDIO_S = 3.0
CLAUDE_IMAGE_WIDTH = 768  # ~440 image tokens per frame: plenty for signs, fast to upload
REPEAT_WINDOW = timedelta(seconds=60)
# Person mode: the conversation so far (same account and session) goes to Claude as earlier turns.
HISTORY_TURNS = 6
HISTORY_WINDOW = timedelta(minutes=15)
PERSON_MODE_FLAG = "personMode"  # admin switch (feature_flags): false = off for that account / everyone
CHAT_MAX_TOKENS = 300
WIDEN_NOW_SECONDS = 30.0
UNDERSTAND_TIME_LIMIT = 1.5  # seconds Claude Haiku may take to name an unknown object word
UNDERSTAND_CACHE = 512
_UNDERSTOOD: OrderedDict[str, dict[str, Any]] = OrderedDict()

# Keep references to fire-and-forget tasks so they are not garbage-collected mid-flight.
_background: set[asyncio.Task[None]] = set()


@dataclass
class AskRequest:
    question: str
    language: Language | None = None
    session_id: str | None = None
    user_id: uuid.UUID | None = None  # whose camera to search (None: no account, nothing to search)
    device_id: uuid.UUID | None = None
    audio: bool = True
    received_at: datetime = field(default_factory=lambda: datetime.now(UTC))
    started: float = field(default_factory=time.perf_counter)


@dataclass
class _Outcome:
    """Everything that ends up in the questions table."""

    question_id: uuid.UUID
    language: Language
    analysis: QuestionAnalysis | None = None
    window: TimeWindow | None = None
    search: SearchResult | None = None
    confidence: Confidence | None = None
    said_not_sure: bool = False
    not_sure_by: str | None = None  # threshold | no_frames | model | filter | refusal
    model_used: str | None = None
    spoken: list[str] = field(default_factory=list)
    raw_answer: str = ""
    safety_hits: int = 0
    latency_ms: dict[str, float] = field(default_factory=dict)
    error: str | None = None
    saved: bool = False
    person: bool = False  # person mode for this answer (PERSON_MODE and the account's switch)


class AskPipeline:
    def __init__(
        self,
        settings: Settings,
        db: Database,
        retriever: FrameSearch,
        images: ImageStore,
        llm: ClaudeClient,
        tts: ElevenLabs | None,
        bus: Bus,
        safety: SafetyFilter,
    ) -> None:
        self.settings = settings
        self.db = db
        self.retriever = retriever
        self.images = images
        self.llm = llm
        self.tts = tts
        self.bus = bus
        self.safety = safety

    @property
    def tts_on(self) -> bool:
        return self.tts is not None and self.tts.available and self.settings.tts_enabled

    # ------------------------------------------------------------------ main entry
    async def run(self, req: AskRequest) -> AsyncIterator[Event]:
        out = _Outcome(question_id=uuid.uuid4(), language=req.language or "en")
        try:
            async for event in self._run(req, out):
                yield event
        finally:
            if not out.saved:
                # The client went away (or we crashed) before "done": still record the question.
                out.error = out.error or "client disconnected"
                task = asyncio.get_running_loop().create_task(self._save(req, out))
                _background.add(task)
                task.add_done_callback(_background.discard)

    async def _run(self, req: AskRequest, out: _Outcome) -> AsyncIterator[Event]:
        with span("ask", question_id=str(out.question_id)):
            # 1. language
            t = time.perf_counter()
            out.language = await self._language(req)

            # 2. what is being asked, about which moment (both may need Claude Haiku: in parallel)
            # (Cloud mode skips Haiku's object names: they only steer the detectors and SigLIP 2.)
            # Person mode: talk that is not about the camera ("how are you?") is answered without frames.
            out.person = await self._person_mode(req)
            first = analyze_question(req.question, out.language, chat=out.person)
            if first.intent == "chat":
                async for event in self._chat(req, out, first):
                    yield event
                return
            understand = _as_is(first) if self.settings.models_off else self._understand(req, first)
            analysis, window, history = await asyncio.gather(
                understand, self._window(req, out.language), self._history(req, out.person)
            )
            out.analysis = analysis
            out.window = window
            out.latency_ms["parse"] = _ms(t)

            # 3. hybrid search (+ widen once when the window came back empty). "Now" only widens to
            #    the last 30 s: describing a view from minutes ago as "in front of you" would mislead.
            with span("ask.search", intent=out.analysis.intent, window=out.window.kind):
                out.search = await self._search(req, out.analysis, out.window)
                if not out.search.frames and out.window.kind in ("now", "default", "just"):
                    reach = (
                        WIDEN_NOW_SECONDS
                        if out.window.kind == "now"
                        else float(self.settings.retention_seconds)
                    )
                    wider = TimeWindow(
                        "just" if out.window.kind == "now" else "earlier",
                        req.received_at - timedelta(seconds=reach),
                        req.received_at,
                        half_life=15.0 if out.window.kind == "now" else 60.0,
                    )
                    out.window = wider
                    out.search = await self._search(req, out.analysis, wider)
            out.latency_ms["embed"] = round(out.search.timings_ms.get("embed", 0.0), 1)
            out.latency_ms["search"] = round(out.search.timings_ms.get("search", 0.0), 1)

            # 4. confidence -> answer with Claude, or "I'm not sure" without calling it. Claude sees
            #    all the frames found, so the strongest evidence among them counts. Cloud mode has no
            #    model signals to gate on (only sharpness and recency): Claude looks at the frames and
            #    says "I'm not sure" itself when none of them answers.
            models_off = self.settings.models_off
            needs_subject = out.analysis.intent == "read" and bool(out.analysis.subject_words)
            gate_intent = "describe" if models_off else out.analysis.intent
            out.confidence = max(
                (
                    compute_confidence(gate_intent, r.signals, needs_subject=needs_subject)
                    for r in out.search.frames
                ),
                key=lambda c: c.value,
                default=compute_confidence(gate_intent, None),
            )
            ASK_CONFIDENCE.observe(out.confidence.value)
            threshold = self.settings.confidence_threshold
            if not out.search.frames:
                out.said_not_sure, out.not_sure_by = True, "no_frames"
            elif out.confidence.value < threshold and not models_off:
                out.said_not_sure, out.not_sure_by = True, "threshold"
            elif not self.llm.available:
                out.error = "ANTHROPIC_API_KEY is not set"

            if not out.said_not_sure and out.error is None:
                escalate = not models_off and out.confidence.value < threshold + self.settings.escalate_margin
                if escalate or await self._is_repeat(req):
                    out.model_used = self.settings.claude_model_hard
                else:
                    out.model_used = self.settings.claude_model_main

            yield self._meta_event(req, out)

            if out.error is not None:
                async for event in self._speak_fixed(req, out, "error", event_type="error"):
                    yield event
            elif out.said_not_sure:
                key = "nothing_seen_yet" if out.not_sure_by == "no_frames" else "not_sure"
                async for event in self._speak_fixed(req, out, key):
                    yield event
            else:
                async for event in self._answer_with_claude(req, out, history):
                    yield event

            out.latency_ms["total"] = _ms(req.started)
            await self._save(req, out)
            yield _done_event(out)

    async def _chat(self, req: AskRequest, out: _Outcome, analysis: QuestionAnalysis) -> AsyncIterator[Event]:
        """Person mode, a chat question (greeting, feelings, thanks, a joke, general knowledge):
        no search and no frames, so never "I'm not sure" for want of a frame. Claude answers in
        the companion's voice with the conversation so far; the safety filter still runs."""
        t = time.perf_counter()
        out.analysis = analysis
        retention = float(self.settings.retention_seconds)
        out.window = parse_time_window(req.question, out.language, req.received_at, retention)
        out.search = SearchResult([], 0)
        out.confidence = compute_confidence("describe", None)
        history, profile = await asyncio.gather(self._history(req, True), self._profile(req, name=True))
        out.latency_ms["parse"] = _ms(t)
        if not self.llm.available:
            out.error = "ANTHROPIC_API_KEY is not set"
        else:
            out.model_used = self.settings.claude_model_main
        yield self._meta_event(req, out)
        if out.error is not None:
            async for event in self._speak_fixed(req, out, "error", event_type="error"):
                yield event
        else:
            content = build_chat_content(req.question, out.language, profile)
            system = system_prompt(models=not self.settings.models_off, person=True)
            async for event in self._stream_claude(
                req, out, system, content, history, frames=0, max_tokens=CHAT_MAX_TOKENS
            ):
                yield event
        out.latency_ms["total"] = _ms(req.started)
        await self._save(req, out)
        yield _done_event(out)

    # ------------------------------------------------------------------ steps
    async def _language(self, req: AskRequest) -> Language:
        if req.language:
            return req.language
        detected, confident = detect_language(req.question)
        if detected and confident:
            return detected
        data = await self.llm.json_task(
            instruction="Which language is this question written in? Answer en, fr or ar.",
            user_text=req.question,
            schema={
                "type": "object",
                "properties": {"language": {"type": "string", "enum": ["en", "fr", "ar"]}},
                "required": ["language"],
                "additionalProperties": False,
            },
            max_tokens=20,
        )
        if data and data.get("language") in ("en", "fr", "ar"):
            language: Language = data["language"]
            return language
        return detected or "en"

    async def _window(self, req: AskRequest, language: Language) -> TimeWindow:
        retention = float(self.settings.retention_seconds)
        window = parse_time_window(req.question, language, req.received_at, retention)
        if not window.needs_llm:
            return window
        # The question talks about time in a way our rules do not cover: ask Claude Haiku.
        data = await self.llm.json_task(
            instruction=(
                "A blind person asks about something their camera saw recently. Convert the time the "
                "question refers to into a range of seconds before now (0 = now). If the question does "
                f"not refer to a time, set has_time to false. Memory only goes back {int(retention)} seconds."
            ),
            user_text=req.question,
            schema={
                "type": "object",
                "properties": {
                    "has_time": {"type": "boolean"},
                    "seconds_ago_from": {"type": "number"},
                    "seconds_ago_to": {"type": "number"},
                },
                "required": ["has_time", "seconds_ago_from", "seconds_ago_to"],
                "additionalProperties": False,
            },
            max_tokens=60,
        )
        if data and data.get("has_time"):
            return window_from_seconds(
                "ago",
                float(data["seconds_ago_from"]),
                float(data["seconds_ago_to"]),
                req.received_at,
                retention,
            )
        return window

    async def _understand(self, req: AskRequest, analysis: QuestionAnalysis) -> QuestionAnalysis:
        """A "find" question whose object word the lexicon does not know ("is there a piano?",
        a dialect word, a typo): ask Claude Haiku for the English name and any vocabulary ids.
        Cached per question, so a repeated question costs nothing."""
        if analysis.intent != "find" or analysis.concepts or not analysis.keywords:
            return analysis
        key = _comparable(req.question)
        data = _UNDERSTOOD.get(key)
        if data is not None:
            _UNDERSTOOD.move_to_end(key)
        else:
            data = await self.llm.json_task(
                instruction=UNDERSTAND_INSTRUCTION,
                user_text=req.question,
                schema=UNDERSTAND_SCHEMA,
                max_tokens=80,
                time_limit=UNDERSTAND_TIME_LIMIT,
            )
            if data is None:
                return analysis  # no answer in time: search with the words we have
            _UNDERSTOOD[key] = data
            while len(_UNDERSTOOD) > UNDERSTAND_CACHE:
                _UNDERSTOOD.popitem(last=False)
        return with_understanding(analysis, data)

    async def _search(self, req: AskRequest, analysis: QuestionAnalysis, window: TimeWindow) -> SearchResult:
        if req.user_id is None:
            return SearchResult([], 0)  # no account: there is no camera to search
        return await self.retriever.search(analysis, window, req.user_id)

    async def _is_repeat(self, req: AskRequest) -> bool:
        """The same question again within a minute means the first answer did not help: escalate."""
        if req.user_id is None:
            return False
        async with self.db.session() as s:
            last = (
                await s.execute(
                    select(Question.question, Question.asked_at)
                    .where(Question.user_id == req.user_id)
                    .order_by(Question.asked_at.desc())
                    .limit(1)
                )
            ).first()
        if last is None or req.received_at - last.asked_at > REPEAT_WINDOW:
            return False
        return _comparable(last.question) == _comparable(req.question)

    def _meta_event(self, req: AskRequest, out: _Outcome) -> Event:
        assert out.window is not None and out.search is not None and out.confidence is not None
        assert out.analysis is not None
        return {
            "type": "meta",
            "question_id": str(out.question_id),
            "language": out.language,
            "intent": out.analysis.intent,
            "window": {"from": _iso(out.window.since), "to": _iso(out.window.until)},
            "confidence": out.confidence.value,
            "said_not_sure": out.said_not_sure,
            "frame_ids": [str(r.frame.id) for r in out.search.frames],
            "model": out.model_used,
            "tts": bool(req.audio and self.tts_on),
        }

    async def _speak_fixed(
        self, req: AskRequest, out: _Outcome, key: str, event_type: str = "text"
    ) -> AsyncIterator[Event]:
        text = phrase(key, out.language)
        out.spoken.append(text)
        event: Event = {"type": event_type, "text": text}
        if event_type == "error":
            event["code"] = "llm_unavailable"
        yield event
        if req.audio and self.tts_on:
            assert self.tts is not None
            audio = await self.tts.cached_phrase(key, out.language)
            if audio:
                out.latency_ms["first_audio"] = _ms(req.started)
                for seq, start in enumerate(range(0, len(audio), AUDIO_EVENT_BYTES)):
                    yield _audio_event(seq, audio[start : start + AUDIO_EVENT_BYTES])

    async def _answer_with_claude(
        self, req: AskRequest, out: _Outcome, history: list[dict[str, Any]] | None = None
    ) -> AsyncIterator[Event]:
        assert out.search is not None and out.model_used is not None
        # Frames go to Claude oldest first, so "earlier" and "now" read naturally.
        chosen = sorted(out.search.frames, key=lambda r: r.frame.captured_at)
        t = time.perf_counter()
        profile, *images = await asyncio.gather(
            self._profile(req, name=out.person), *(self._image_b64(r) for r in chosen)
        )
        frames = [(r, img) for r, img in zip(chosen, images, strict=True) if img is not None]
        out.latency_ms["images"] = _ms(t)
        if not frames:
            out.said_not_sure, out.not_sure_by, out.model_used = True, "no_frames", None
            async for event in self._speak_fixed(req, out, "nothing_seen_yet"):
                yield event
            return

        models = not self.settings.models_off
        content = build_user_content(
            req.question, out.language, frames, req.received_at, profile=profile, models=models
        )
        system = system_prompt(models=models, person=out.person)
        async for event in self._stream_claude(req, out, system, content, history, frames=len(frames)):
            yield event

    async def _stream_claude(
        self,
        req: AskRequest,
        out: _Outcome,
        system: str,
        content: list[dict[str, Any]],
        history: list[dict[str, Any]] | None,
        frames: int,
        max_tokens: int = 400,
    ) -> AsyncIterator[Event]:
        """Claude streams -> sentences -> "safe" filter -> text events (+ ElevenLabs audio)."""
        assert out.model_used is not None
        events: asyncio.Queue[Event | None] = asyncio.Queue()
        # (sentence, send its text event): with a voice, each sentence's text goes out together with
        # its first audio chunk, so the phone (which falls back to its own voice when no audio follows a
        # sentence within ~1.2 s) never gives up on ElevenLabs audio that is merely a little late.
        sentences: asyncio.Queue[tuple[str, bool] | None] = asyncio.Queue()
        deltas: asyncio.Queue[str | None] = asyncio.Queue()
        llm_result = LLMResult(model=out.model_used)
        llm_started = time.perf_counter()

        async def run_llm() -> None:
            try:
                with span("ask.claude", model=out.model_used, frames=frames):
                    kwargs: dict[str, Any] = {"history": history} if history else {}
                    if max_tokens != 400:
                        kwargs["max_tokens"] = max_tokens
                    await self.llm.produce_answer(
                        model=out.model_used or self.settings.claude_model_main,
                        system=system,
                        content=content,
                        sink=deltas.put_nowait,
                        result=llm_result,
                        **kwargs,
                    )
            finally:
                deltas.put_nowait(None)

        async def run_tts() -> None:
            """Speak sentences one after another; audio chunks go out as soon as they arrive."""
            seq = 0

            async def speak(sentence: str, text_sent: list[bool]) -> None:
                nonlocal seq
                assert self.tts is not None
                started = time.perf_counter()
                send_text = lambda: _send_text_once(sentence, text_sent)  # noqa: E731
                # ElevenLabs slower than TEXT_WAIT_FOR_AUDIO_S: the text goes out anyway.
                watchdog = asyncio.get_running_loop().call_later(TEXT_WAIT_FOR_AUDIO_S, send_text)
                try:
                    with span("ask.tts", language=out.language, chars=len(sentence)):
                        async for pcm in self.tts.stream_pcm(sentence, out.language):
                            send_text()
                            if "first_audio" not in out.latency_ms:
                                out.latency_ms["tts_first_audio"] = _ms(started)
                                out.latency_ms["first_audio"] = _ms(req.started)
                            for start in range(0, len(pcm), AUDIO_EVENT_BYTES):
                                events.put_nowait(_audio_event(seq, pcm[start : start + AUDIO_EVENT_BYTES]))
                                seq += 1
                finally:
                    watchdog.cancel()
                    send_text()  # no audio at all for this sentence: the text still goes out

            def _send_text_once(sentence: str, text_sent: list[bool]) -> None:
                if not text_sent[0]:
                    text_sent[0] = True
                    events.put_nowait({"type": "text", "text": sentence})

            text_index = 0
            failed = False
            while (item := await sentences.get()) is not None:
                sentence, with_text = item
                text_sent = [not with_text]
                if not failed and self.tts is not None:
                    try:
                        await speak(sentence, text_sent)
                    except Exception as exc:
                        log.warning("ask.tts_failed", error=str(exc)[:200])
                        failed = True  # the phone speaks this sentence and the rest itself
                        _send_text_once(sentence, text_sent)
                        events.put_nowait({"type": "tts_unavailable", "from_text_index": text_index})
                else:
                    _send_text_once(sentence, text_sent)
                text_index += 1

        llm_task = asyncio.create_task(run_llm())
        tts_task = asyncio.create_task(run_tts()) if req.audio and self.tts_on else None
        splitter = SentenceSplitter()

        def emit(sentence: str) -> None:
            verdict = self.safety.check(sentence)
            if verdict.blocked:
                out.safety_hits += 1
                SAFETY_FILTER_HITS.labels(language=out.language).inc()
                log.warning("ask.safety_filter_dropped", matches=list(verdict.matches))
                return
            if not out.spoken:
                out.latency_ms["first_sentence"] = _ms(req.started)
            out.spoken.append(sentence)
            if tts_task is not None:
                sentences.put_nowait((sentence, True))  # run_tts sends the text with its audio
            else:
                events.put_nowait({"type": "text", "text": sentence})

        async def pump() -> None:
            """Turn Claude deltas into filtered sentences, then close the queues."""
            try:
                while (delta := await deltas.get()) is not None:
                    for sentence in splitter.feed(delta):
                        emit(sentence)
                for sentence in splitter.flush():
                    emit(sentence)
                await llm_task  # re-raises an LLM failure here
            except LLMRefused:
                out.not_sure_by = "refusal"
            except LLMUnavailable as exc:
                out.error = str(exc)
            except Exception as exc:  # a bug must still end in a spoken apology, not a broken stream
                log.exception("ask.pipeline_failed")
                out.error = f"internal error: {type(exc).__name__}"
            finally:
                if not out.spoken:
                    # Nothing passed (refusal, everything filtered, or an error before any text).
                    key = "error" if out.error else "not_sure"
                    if out.error is None:
                        out.said_not_sure = True
                        out.not_sure_by = out.not_sure_by or ("filter" if out.safety_hits else "model")
                    text = phrase(key, out.language)
                    out.spoken.append(text)
                    event: Event = {"type": "error" if out.error else "text", "text": text}
                    if out.error:
                        event["code"] = "llm_unavailable"
                    if tts_task is not None and not out.error:
                        sentences.put_nowait((text, True))  # the text goes out with its audio
                    else:
                        events.put_nowait(event)
                        if tts_task is not None:
                            sentences.put_nowait((text, False))
                if tts_task is not None:
                    sentences.put_nowait(None)
                    await tts_task
                events.put_nowait(None)

        pump_task = asyncio.create_task(pump())
        try:
            while (item := await events.get()) is not None:
                yield item
            await pump_task
        finally:
            for task in (llm_task, tts_task, pump_task):
                if task is not None and not task.done():
                    task.cancel()

        out.raw_answer = llm_result.text
        out.model_used = llm_result.model if llm_result.text else out.model_used
        if llm_result.first_token_ms is not None:
            out.latency_ms["llm_first_token"] = round(llm_result.first_token_ms, 1)
        out.latency_ms["llm_total"] = _ms(llm_started)
        if out.spoken and _is_not_sure(out.spoken[0], out.language) and out.not_sure_by is None:
            out.said_not_sure, out.not_sure_by = True, "model"
        log.info(
            "ask.answered",
            model=out.model_used,
            usage=llm_result.usage,
            first_token_ms=llm_result.first_token_ms,
            safety_hits=out.safety_hits,
        )

    async def _person_mode(self, req: AskRequest) -> bool:
        """PERSON_MODE, unless the admin switch "personMode" is off for this account (its own row
        wins over the everyone-row). A failed lookup keeps the setting."""
        if not self.settings.person_mode:
            return False
        if req.user_id is None:
            return True
        try:
            async with self.db.session() as s:
                rows = (
                    await s.execute(
                        select(FeatureFlag.user_id, FeatureFlag.enabled).where(
                            FeatureFlag.key == PERSON_MODE_FLAG,
                            or_(FeatureFlag.user_id.is_(None), FeatureFlag.user_id == req.user_id),
                        )
                    )
                ).all()
        except Exception as exc:
            log.warning("ask.person_mode_lookup_failed", error=str(exc)[:200])
            return True
        own = [bool(enabled) for user_id, enabled in rows if user_id is not None]
        everyone = [bool(enabled) for user_id, enabled in rows if user_id is None]
        return (own or everyone or [True])[0]

    async def _history(self, req: AskRequest, person: bool) -> list[dict[str, Any]]:
        """Person mode: the last HISTORY_TURNS exchanges of this account and session within
        HISTORY_WINDOW, oldest first, as earlier user/assistant turns (text only)."""
        if not person or req.user_id is None:
            return []
        query = select(Question.question, Question.answer).where(
            Question.user_id == req.user_id,
            Question.asked_at >= req.received_at - HISTORY_WINDOW,
            Question.asked_at < req.received_at,
            Question.error.is_(None),
            Question.answer != "",
        )
        if req.session_id:
            query = query.where(Question.session_id == req.session_id)
        try:
            async with self.db.session() as s:
                rows = (await s.execute(query.order_by(Question.asked_at.desc()).limit(HISTORY_TURNS))).all()
        except Exception as exc:  # no memory is better than no answer
            log.warning("ask.history_load_failed", error=str(exc)[:200])
            return []
        return history_messages([(r.question, r.answer) for r in reversed(rows)])

    async def _profile(self, req: AskRequest, name: bool = False) -> str | None:
        """The family's setup survey about this person, as a note for Claude (None if there is none).
        `name` (person mode): with the name they like to be called."""
        if req.user_id is None:
            return None
        try:
            async with self.db.session() as s:
                profile = await s.get(PersonProfile, req.user_id)
        except Exception as exc:  # a missing survey must never cost the person their answer
            log.warning("ask.profile_load_failed", error=str(exc)[:200])
            return None
        return profile_note(profile, name=name)

    async def _image_b64(self, ranked: RankedFrame) -> str | None:
        data = await self.images.get(ranked.frame.image_key)
        if data is None:
            return None  # deleted by the retention job a moment ago
        return await asyncio.to_thread(shrink_jpeg_b64, data)

    # ------------------------------------------------------------------ persistence
    async def _save(self, req: AskRequest, out: _Outcome) -> None:
        if out.saved:
            return
        out.saved = True
        outcome = "error" if out.error else ("not_sure" if out.said_not_sure else "answered")
        ASK_TOTAL.labels(language=out.language, outcome=outcome).inc()
        for step, ms in out.latency_ms.items():
            ASK_STEP_SECONDS.labels(step=step).observe(ms / 1000)
        conf = out.confidence
        row = Question(
            id=out.question_id,
            asked_at=req.received_at,
            user_id=req.user_id,
            device_id=req.device_id,
            session_id=req.session_id,
            language=out.language,
            question=req.question,
            answer=" ".join(out.spoken),
            raw_answer=out.raw_answer,
            intent=out.analysis.intent if out.analysis else "describe",
            window_from=out.window.since if out.window else None,
            window_to=out.window.until if out.window else None,
            frame_ids=[r.frame.id for r in out.search.frames] if out.search else [],
            confidence=conf.value if conf else 0.0,
            signals={
                **(conf.as_dict() if conf else {}),
                "not_sure_by": out.not_sure_by,
                "window_kind": out.window.kind if out.window else None,
                "candidates": out.search.candidates if out.search else 0,
                "targets": out.analysis.targets if out.analysis else [],
                "keywords": out.analysis.keywords if out.analysis else [],
                "concepts": out.analysis.concepts if out.analysis else [],
                "understood_by": out.analysis.understood_by if out.analysis else None,
                "frames": [
                    {
                        "id": str(r.frame.id),
                        "rank": round(r.rank, 4),
                        **{k: round(float(v), 4) for k, v in vars(r.signals).items()},
                    }
                    for r in (out.search.frames if out.search else [])
                ],
            },
            said_not_sure=out.said_not_sure,
            latency_ms=out.latency_ms,
            model_used=out.model_used if not out.said_not_sure else None,
            safety_hits=out.safety_hits,
            error=out.error,
        )
        try:
            async with self.db.session() as s:
                s.add(row)
            await self.bus.publish(QA, {"question_id": str(out.question_id)})
        except Exception:
            log.exception("ask.save_failed", question_id=str(out.question_id))


def shrink_jpeg_b64(data: bytes) -> str:
    original = Image.open(io.BytesIO(data))
    if original.width > CLAUDE_IMAGE_WIDTH:
        height = round(original.height * CLAUDE_IMAGE_WIDTH / original.width)
        resized = original.convert("RGB").resize((CLAUDE_IMAGE_WIDTH, height), Image.Resampling.LANCZOS)
        buffer = io.BytesIO()
        resized.save(buffer, format="JPEG", quality=82)
        data = buffer.getvalue()
    return base64.standard_b64encode(data).decode("ascii")


async def _as_is(analysis: QuestionAnalysis) -> QuestionAnalysis:
    return analysis


def _done_event(out: _Outcome) -> Event:
    return {
        "type": "done",
        "answer": " ".join(out.spoken),
        "latency_ms": out.latency_ms,
        "safety_hits": out.safety_hits,
    }


def _audio_event(seq: int, pcm: bytes) -> Event:
    return {
        "type": "audio",
        "seq": seq,
        "format": AUDIO_FORMAT,
        "data": base64.b64encode(pcm).decode("ascii"),
    }


def _comparable(question: str) -> str:
    """For "is this the same question again?": ignore case, accents' forms and punctuation."""
    return " ".join(re.sub(r"[^\w\s]", " ", normalize_for_rules(question)).split())


def _is_not_sure(sentence: str, language: Language) -> bool:
    first = phrase("not_sure", language).split(".")[0]
    return normalize_for_rules(first) in normalize_for_rules(sentence)


def _ms(since: float) -> float:
    return round((time.perf_counter() - since) * 1000, 1)


def _iso(dt: datetime) -> str:
    return dt.astimezone(UTC).isoformat().replace("+00:00", "Z")
