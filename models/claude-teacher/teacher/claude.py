"""The two Claude calls (NAME and VERIFY), built on the official `anthropic` SDK.

Call pattern copied from server/blinder/ask/llm.py:
- AsyncAnthropic with an explicit timeout and SDK retries (429 / 5xx / connection errors).
- Streaming, then `get_final_message()`.
- Server-side refusal fallback beta (`fallbacks="default"`) on the models that support it
  (Opus 5.5 here; Haiku 5.5 has no server-side fallback). If the API rejects it, retry plain once.
- Structured JSON through `output_config.format` (json_schema). No assistant prefill, no
  temperature/top_p, no budget_tokens: thinking stays adaptive, `effort` is the only dial.
- `stop_reason == "refusal"` -> `Refused` (the pipeline skips that image and logs it).
"""

from __future__ import annotations

import base64
import io
import json
import re
import threading
from dataclasses import dataclass, field
from typing import Any, Protocol

from .cost import BATCH_FACTOR, CostTracker, Usage, price_for

FALLBACK_BETA = "server-side-fallback-2026-07-01"
FALLBACK_MODELS = ("claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5", "claude-fable")

NAME_SCHEMA: dict[str, Any] = {
    "type": "object",
    "properties": {
        "objects": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "name": {"type": "string", "description": "short plain English noun phrase, singular"},
                    "detail": {"type": "string", "description": "brand, colour, readable text; '' if none"},
                    "where": {"type": "string", "description": "short location words"},
                },
                "required": ["name", "detail", "where"],
                "additionalProperties": False,
            },
        }
    },
    "required": ["objects"],
    "additionalProperties": False,
}

VERIFY_SCHEMA: dict[str, Any] = {
    "type": "object",
    "properties": {
        "answers": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "crop": {"type": "integer"},
                    "verdict": {"type": "string", "enum": ["yes", "no", "other"]},
                    "correct_name": {"type": "string", "description": "only for 'other'; '' otherwise"},
                },
                "required": ["crop", "verdict", "correct_name"],
                "additionalProperties": False,
            },
        }
    },
    "required": ["answers"],
    "additionalProperties": False,
}

NAME_SYSTEM = """You label photos to train an object detector for an iPhone app that helps blind and low-vision people find things and move around safely.

List every distinct kind of physical object you can see in the photo.

Rules for each entry:
- name: a short, plain English noun phrase for the object category, singular and lowercase, the words a person would use (e.g. "phone charger", "door handle", "stop sign", "office chair", "trash can"). No brand names, colours or adjectives of state in the name; those go in detail.
- detail: brand, colour, material, state (open/closed) and any readable text on it, quoted exactly. Empty string if nothing useful.
- where: a few location words ("left edge", "centre, on the table", "background right", "several along the wall").

Coverage:
- Include small items (keys, cups, cables, remote controls, light switches, sockets), signs and text-bearing objects (labels, posters, screens, notices, number plates), and every navigation hazard or aid: stairs, step, curb, ramp, pole, bollard, hole, open manhole, door, gate, handrail, low branch, puddle, wet floor sign, construction barrier.
- If there are several of the same kind, list that kind once and say how many in where.
- Skip plain background surfaces (sky, wall, floor, ceiling, ground, road) unless they carry a hazard, and skip things you cannot name confidently because they are too small, blurred or hidden.
- People: say "person" (or "child"); never identify anyone or describe faces.
- At most 40 entries, most useful first."""

VERIFY_SYSTEM = """You check boxes that an automatic detector drew while looking for named objects. They will become training labels, so wrong boxes are worse than missing ones.

Each crop shows one box with a little surrounding context. For each crop answer:
- "yes" if the main thing filling the crop is the named object (partly visible or unusual-looking still counts);
- "other" if the crop clearly shows one specific different object; put its short plain English noun phrase (singular, lowercase, no brand) in correct_name;
- "no" if it is mostly background, a mix of things, a tiny part of something, or too unclear to tell.

Answer once for every crop number. correct_name is an empty string unless the verdict is "other". Never identify people; "person" is the right name for anyone."""


class Refused(RuntimeError):
    """Claude (and its fallback, if any) declined this request."""


class Truncated(RuntimeError):
    """Hit max_tokens before the JSON was complete."""


class BudgetExhausted(RuntimeError):
    """Sending this request could take the running total past the hard cap."""


def _image_tokens(b64: str) -> int:
    from PIL import Image

    with Image.open(io.BytesIO(base64.b64decode(b64))) as im:
        w, h = im.size
    return max(1, round(w * h / 750))


def estimate_input_tokens(params: dict[str, Any]) -> int:
    """Rough prompt size: images ~ w*h/750 tokens, text ~ chars/4."""
    tokens = sum(len(b["text"]) for b in params["system"]) // 4
    for block in params["messages"][0]["content"]:
        if block["type"] == "text":
            tokens += len(block["text"]) // 4 + 2
        elif block["type"] == "image":
            tokens += _image_tokens(block["source"]["data"])
    return tokens + 10


def worst_case_cost(params: dict[str, Any], *, batch: bool = False, input_margin: float = 1.3) -> float:
    """Upper bound for one request: the estimated prompt (+30%, and as a cache write) plus max_tokens of output."""
    price_in, price_out = price_for(params["model"])
    dollars = (estimate_input_tokens(params) * input_margin * 1.25 * price_in + params["max_tokens"] * price_out) / 1e6
    return dollars * (BATCH_FACTOR if batch else 1.0)


@dataclass
class Budget:
    """Hard cap on the running total: work is only sent if spent + reserved + its worst case fits."""

    cap: float
    tracker: CostTracker
    reserved: float = 0.0
    _lock: threading.Lock = field(default_factory=threading.Lock, repr=False)

    def try_reserve(self, amount: float) -> bool:
        with self._lock:
            if self.tracker.total + self.reserved + amount > self.cap:
                return False
            self.reserved += amount
            return True

    def release(self, amount: float) -> None:
        with self._lock:
            self.reserved = max(0.0, self.reserved - amount)

    def headroom(self) -> float:
        with self._lock:
            return self.cap - self.tracker.total - self.reserved


class Transport(Protocol):
    async def send(self, params: dict[str, Any], *, use_fallback: bool, tag: str) -> Any: ...


class AnthropicTransport:
    """Real API calls: streaming + server-side refusal fallback, as in server/blinder/ask/llm.py."""

    def __init__(self, api_key: str, *, timeout_s: float = 300.0, max_retries: int = 3) -> None:
        import anthropic
        from anthropic import AsyncAnthropic

        self._anthropic = anthropic
        self.client = AsyncAnthropic(
            api_key=api_key,
            timeout=anthropic.Timeout(timeout_s, connect=10.0),
            max_retries=max_retries,
        )

    async def send(self, params: dict[str, Any], *, use_fallback: bool, tag: str) -> Any:
        if use_fallback:
            try:
                return await self._stream(params, use_fallback=True)
            except self._anthropic.BadRequestError as exc:
                # Defensive: if this API version rejects the fallback beta, retry once without it.
                print(f"  ! {tag}: fallback rejected ({str(exc)[:120]}), retrying without it")
        return await self._stream(params, use_fallback=False)

    async def _stream(self, params: dict[str, Any], *, use_fallback: bool) -> Any:
        if use_fallback:
            cm: Any = self.client.beta.messages.stream(**params, betas=[FALLBACK_BETA], fallbacks="default")
        else:
            cm = self.client.messages.stream(**params)
        async with cm as stream:
            return await stream.get_final_message()


@dataclass
class NamedObject:
    name: str
    detail: str = ""
    where: str = ""


@dataclass
class NameResult:
    objects: list[NamedObject]
    raw_text: str
    model: str
    stop_reason: str | None
    usage: Usage


@dataclass
class Verdict:
    crop: int
    verdict: str  # yes | no | other
    correct_name: str = ""


@dataclass
class VerifyResult:
    verdicts: dict[int, Verdict]
    raw_text: str
    model: str
    stop_reason: str | None
    usage: Usage


@dataclass
class CropQuestion:
    crop: int
    name: str
    b64: str


_ARTICLES = re.compile(r"^(a|an|the|some|one|two|three|several)\s+")


def normalize_name(name: str) -> str:
    """'  The Door-Handle. ' -> 'door-handle'; lowercase, single spaces, no leading article."""
    n = name.strip().lower()
    n = re.sub(r"[\"'`.,;:!?()\[\]{}]", "", n)
    n = re.sub(r"\s+", " ", n).strip()
    n = _ARTICLES.sub("", n)
    return n.strip()


def text_of(message: Any) -> str:
    return "".join(getattr(b, "text", "") for b in message.content if getattr(b, "type", None) == "text")


def parse_name_json(text: str) -> list[NamedObject]:
    data = json.loads(text)
    seen: set[str] = set()
    out: list[NamedObject] = []
    for item in data.get("objects", []):
        name = normalize_name(str(item.get("name", "")))
        if not name or name in seen:
            continue
        seen.add(name)
        out.append(NamedObject(name, str(item.get("detail", "") or "").strip(), str(item.get("where", "") or "").strip()))
    return out


def parse_verify_json(text: str, expected: list[int]) -> dict[int, Verdict]:
    """Verdicts keyed by crop number. Crops Claude skipped count as 'no' (never keep unchecked boxes)."""
    data = json.loads(text)
    out: dict[int, Verdict] = {}
    for item in data.get("answers", []):
        try:
            crop = int(item.get("crop"))
        except (TypeError, ValueError):
            continue
        verdict = str(item.get("verdict", "no")).lower()
        if verdict not in ("yes", "no", "other"):
            verdict = "no"
        correct = normalize_name(str(item.get("correct_name", "") or ""))
        if verdict == "other" and not correct:
            verdict = "no"
        out[crop] = Verdict(crop, verdict, correct if verdict == "other" else "")
    for crop in expected:
        out.setdefault(crop, Verdict(crop, "no"))
    return {k: v for k, v in out.items() if k in set(expected)}


def _supports_fallback(model: str) -> bool:
    return any(model.startswith(m) for m in FALLBACK_MODELS)


@dataclass
class Teacher:
    transport: Transport
    model: str
    tracker: CostTracker
    effort: str = "low"
    # Pilot outputs (adaptive thinking included) were 300-500 tokens per call; these caps leave ~4x
    # room and keep the worst case per request small enough for the hard budget to be useful.
    name_max_tokens: int = 2000
    verify_max_tokens: int = 1200
    refusal_fallback: bool = True
    budget: Budget | None = None

    # ---- request builders (also used by --batch) ----
    def _base(self, system: str, content: list[dict[str, Any]], schema: dict[str, Any], max_tokens: int) -> dict[str, Any]:
        return {
            "model": self.model,
            "max_tokens": max_tokens,
            # Fixed instructions first, cached: repeated calls pay ~10% for them once the prefix is long enough.
            "system": [{"type": "text", "text": system, "cache_control": {"type": "ephemeral"}}],
            "messages": [{"role": "user", "content": content}],
            "output_config": {"effort": self.effort, "format": {"type": "json_schema", "schema": schema}},
        }

    def name_params(self, image_b64: str) -> dict[str, Any]:
        content = [
            {"type": "image", "source": {"type": "base64", "media_type": "image/jpeg", "data": image_b64}},
            {"type": "text", "text": "List every visible object in this photo."},
        ]
        return self._base(NAME_SYSTEM, content, NAME_SCHEMA, self.name_max_tokens)

    def verify_params(self, crops: list[CropQuestion]) -> dict[str, Any]:
        content: list[dict[str, Any]] = []
        for c in crops:
            content.append({"type": "text", "text": f'Crop {c.crop}: is this a "{c.name}"?'})
            content.append({"type": "image", "source": {"type": "base64", "media_type": "image/jpeg", "data": c.b64}})
        nums = ", ".join(str(c.crop) for c in crops)
        content.append({"type": "text", "text": f"Answer for every crop: {nums}."})
        return self._base(VERIFY_SYSTEM, content, VERIFY_SCHEMA, self.verify_max_tokens)

    # ---- response handling (shared by streaming and batch) ----
    def account(self, phase: str, image: str, message: Any, *, batch: bool = False) -> tuple[str, Usage, str]:
        usage = Usage.from_sdk(message.usage)
        model = getattr(message, "model", None) or self.model
        self.tracker.add(phase=phase, image=image, model=model, usage=usage, batch=batch, stop_reason=message.stop_reason)
        return text_of(message), usage, model

    def _check_stop(self, message: Any, tag: str) -> None:
        if message.stop_reason == "refusal":
            details = getattr(message, "stop_details", None)
            raise Refused(f"{tag}: {getattr(details, 'category', None) or details or 'refused'}")
        if message.stop_reason == "max_tokens":
            raise Truncated(f"{tag}: hit max_tokens")

    def name_from_message(self, image: str, message: Any, *, batch: bool = False) -> NameResult:
        text, usage, model = self.account("name", image, message, batch=batch)
        self._check_stop(message, f"{image} name")
        return NameResult(parse_name_json(text), text, model, message.stop_reason, usage)

    def verify_from_message(
        self, image: str, crops: list[CropQuestion], message: Any, *, batch: bool = False
    ) -> VerifyResult:
        text, usage, model = self.account("verify", image, message, batch=batch)
        self._check_stop(message, f"{image} verify")
        verdicts = parse_verify_json(text, [c.crop for c in crops])
        return VerifyResult(verdicts, text, model, message.stop_reason, usage)

    # ---- live calls ----
    async def _send(self, params: dict[str, Any], tag: str) -> Any:
        use_fallback = self.refusal_fallback and _supports_fallback(self.model)
        if self.budget is None:
            return await self.transport.send(params, use_fallback=use_fallback, tag=tag)
        # A refusal fallback can bill the request on a pricier model: count Opus 5 rates then.
        worst = worst_case_cost(params) * (1.25 if use_fallback else 1.0)
        if not self.budget.try_reserve(worst):
            raise BudgetExhausted(f"{tag}: ${self.budget.tracker.total:.2f} spent, cap ${self.budget.cap:.2f}")
        try:
            return await self.transport.send(params, use_fallback=use_fallback, tag=tag)
        finally:
            self.budget.release(worst)

    async def name(self, image: str, image_b64: str) -> NameResult:
        message = await self._send(self.name_params(image_b64), tag=f"{image}:name")
        return self.name_from_message(image, message)

    async def verify(self, image: str, crops: list[CropQuestion]) -> VerifyResult:
        message = await self._send(self.verify_params(crops), tag=f"{image}:verify")
        return self.verify_from_message(image, crops, message)
