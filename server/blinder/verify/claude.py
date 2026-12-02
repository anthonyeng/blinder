"""One Claude look per cycle at a phone's frame with its detector boxes drawn and numbered.

Claude answers in structured JSON (output_config json_schema): for every numbered box what it
really is and whether the phone's name was right, plus up to 5 clearly visible objects no box
covers. Client setup, per-model thinking/effort and refusal fallback follow blinder/ask/llm.py.

Spending is capped: every response's usage is priced and a cycle is skipped while the last hour
cost VERIFY_MAX_USD_PER_HOUR or more. When the API refuses (e.g. 400 "You have reached your
specified API usage limits") calls stop, a log line goes out at most once a minute, and one tiny
call every PROBE_SECONDS checks whether Claude answers again.
"""

from __future__ import annotations

import asyncio
import json
import time
from collections import deque
from collections.abc import Callable, Sequence
from dataclasses import dataclass, field
from typing import Any

import anthropic
from anthropic import AsyncAnthropic

from blinder.ask.llm import FALLBACK_BETA, _request_options
from blinder.ask.safety import SafetyFilter, default_filter
from blinder.config import Settings
from blinder.logs import get_logger
from blinder.metrics import LLM_TOKENS
from blinder.usage import record_ai_usage
from blinder.verify.boxes import Box, pixel_to_normalized

log = get_logger(__name__)

MAX_MISSED = 5
MAX_LABEL = 40
CALL_TIMEOUT = 10.0  # seconds; a cycle is every ~2 s, a late answer is useless
PROBE_SECONDS = 180.0  # while the API refuses: one tiny call this often
LOG_EVERY = 60.0  # at most one "still refused" / "over budget" line a minute

# USD per million tokens (input, output). Cache reads cost 10 % of input, cache writes 125 %.
# Unknown models are priced like Opus so the budget errs on the safe side.
PRICES: dict[str, tuple[float, float]] = {
    "claude-haiku-5-5": (0.10, 0.50),
    "claude-sonnet-5-5": (2.00, 10.00),
    "claude-opus-5-5": (4.00, 20.00),
}
DEFAULT_PRICE = (4.00, 20.00)

INSTRUCTION = """\
You check an object detector on a blind person's phone camera, live. The detector's boxes are \
drawn on the image, each with its number in a tag at its top-left corner. The detector often \
forces an object it does not know into the nearest name it knows (a wallet called "cell phone", \
a bird statue called "bowl"), so judge every box yourself, from the picture.

For each numbered box:
- label: what the main object inside that box really is: a short, plain English noun of 1-3 \
words ("wallet", "bird statue", "headphones", "laptop"). If the box holds no clear object, "nothing".
- correct: true only when the detector's name fits that object (synonyms count: "cell phone" \
and "phone", "tv" and "screen", "dining table" and "table").
- confidence: 0 to 1, how sure you are of your label.

Then missed: up to 5 clearly visible objects that no box covers and that a blind person would \
want to know about (obstacles, doors, stairs, signs, and things people look for: keys, wallet, \
phone, glasses, headphones, cups, bags). Not walls, floor, ceiling or windows' view. Each with \
label, box [x1, y1, x2, y2] in pixels of this image, and confidence. Empty when there are none.

People: only ever "person"; never identify anyone or describe faces (they are blurred on purpose)."""

SCHEMA: dict[str, Any] = {
    "type": "object",
    "properties": {
        "boxes": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "n": {"type": "integer"},
                    "label": {"type": "string"},
                    "correct": {"type": "boolean"},
                    "confidence": {"type": "number"},
                },
                "required": ["n", "label", "correct", "confidence"],
                "additionalProperties": False,
            },
        },
        "missed": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "label": {"type": "string"},
                    "box": {"type": "array", "items": {"type": "number"}},
                    "confidence": {"type": "number"},
                },
                "required": ["label", "box", "confidence"],
                "additionalProperties": False,
            },
        },
    },
    "required": ["boxes", "missed"],
    "additionalProperties": False,
}


# ---------------------------------------------------------------------- inputs and outputs
@dataclass
class Numbered:
    """One phone box as Claude sees it: its number and the detector's name for it."""

    n: int
    id: str
    name: str
    conf: float
    src: str
    box: Box


@dataclass
class BoxVerdict:
    n: int
    label: str
    correct: bool
    confidence: float


@dataclass
class Missed:
    label: str
    box: Box
    confidence: float


@dataclass
class Verdict:
    boxes: list[BoxVerdict] = field(default_factory=list)
    missed: list[Missed] = field(default_factory=list)


def user_text(numbered: Sequence[Numbered], width: int, height: int) -> str:
    lines = [f"The image is {width}x{height} pixels."]
    if numbered:
        lines.append("Detector boxes:")
        lines += [f"{b.n}. {b.name} ({round(b.conf * 100)}%)" for b in numbered]
    else:
        lines.append("The detector drew no boxes on this frame; boxes is then empty.")
    return "\n".join(lines)


def _label(raw: Any) -> str:
    text = " ".join(str(raw or "").replace("_", " ").split()).strip(" .,;:").lower()
    return text[:MAX_LABEL]


def _confidence(raw: Any) -> float:
    try:
        return round(min(1.0, max(0.0, float(raw))), 2)
    except (TypeError, ValueError):
        return 0.0


def parse_verdict(
    data: Any,
    numbered: Sequence[Numbered],
    width: int,
    height: int,
    safety: SafetyFilter | None = None,
) -> Verdict | None:
    """Claude's JSON -> a Verdict, keeping only what is well formed: known box numbers (once
    each), non-empty labels that pass the "safe" word filter, boxes inside the image."""
    if not isinstance(data, dict):
        return None
    known = {b.n for b in numbered}
    verdict = Verdict()
    seen: set[int] = set()
    for item in data.get("boxes") or []:
        if not isinstance(item, dict):
            continue
        try:
            n = int(item["n"])
        except (KeyError, TypeError, ValueError):
            continue
        label = _label(item.get("label"))
        if n not in known or n in seen or not label or (safety and safety.is_blocked(label)):
            continue
        seen.add(n)
        verdict.boxes.append(
            BoxVerdict(n, label, item.get("correct") is True, _confidence(item.get("confidence")))
        )
    for item in data.get("missed") or []:
        if len(verdict.missed) >= MAX_MISSED:
            break
        if not isinstance(item, dict):
            continue
        label = _label(item.get("label"))
        box = pixel_to_normalized(item.get("box"), width, height)
        if not label or label == "nothing" or box is None or (safety and safety.is_blocked(label)):
            continue
        verdict.missed.append(Missed(label, box, _confidence(item.get("confidence", 0.5))))
    return verdict


# ---------------------------------------------------------------------- money
def price_of(model: str, usage: dict[str, int]) -> float:
    """USD for one response's usage {input, output, cache_read, cache_write}."""
    per_in, per_out = next((p for name, p in PRICES.items() if model.startswith(name)), DEFAULT_PRICE)
    return (
        usage.get("input", 0) * per_in
        + usage.get("output", 0) * per_out
        + usage.get("cache_read", 0) * per_in * 0.1
        + usage.get("cache_write", 0) * per_in * 1.25
    ) / 1_000_000


class Budget:
    """Rolling one-hour spend. `allowed()` is False while the last 60 minutes cost the limit."""

    def __init__(self, max_usd_per_hour: float, clock: Callable[[], float] = time.monotonic) -> None:
        self.max_usd_per_hour = max_usd_per_hour
        self.clock = clock
        self._spent: deque[tuple[float, float]] = deque()
        self.total_usd = 0.0
        self.calls = 0
        self.started = clock()

    def add(self, usd: float) -> None:
        self._spent.append((self.clock(), usd))
        self.total_usd += usd
        self.calls += 1

    def last_hour(self) -> float:
        cutoff = self.clock() - 3600.0
        while self._spent and self._spent[0][0] < cutoff:
            self._spent.popleft()
        return sum(usd for _, usd in self._spent)

    def allowed(self) -> bool:
        return self.last_hour() < self.max_usd_per_hour

    def per_hour(self) -> float:
        """Average spend per hour since start (for the logs; the cap uses last_hour)."""
        hours = max(1 / 60, (self.clock() - self.started) / 3600.0)
        return self.total_usd / hours


# ---------------------------------------------------------------------- API refusals
def is_usage_limit(exc: BaseException) -> bool:
    return isinstance(exc, anthropic.BadRequestError) and "usage limit" in str(exc).lower()


class Gate:
    """Whether to call Claude now. Closed after an API refusal: usage limits reopen only after a
    tiny probe call succeeds (every PROBE_SECONDS); other errors back off 5 s doubling to 5 min."""

    def __init__(self, clock: Callable[[], float] = time.monotonic) -> None:
        self.clock = clock
        self.reason: str | None = None
        self.until = 0.0
        self.needs_probe = False
        self._backoff = 5.0
        self._last_log = -1e9

    @property
    def open(self) -> bool:
        return self.reason is None

    def due(self) -> bool:
        """True when calls may go out (open), or the wait is over (probe or retry now)."""
        return self.reason is None or self.clock() >= self.until

    def failed(self, exc: BaseException) -> None:
        if is_usage_limit(exc):
            self.reason, self.needs_probe = "usage limit reached", True
            self.until = self.clock() + PROBE_SECONDS
        else:
            status = getattr(exc, "status_code", None)
            self.reason = f"API error {status}" if status else type(exc).__name__
            self.needs_probe = False
            self.until = self.clock() + self._backoff
            self._backoff = min(300.0, self._backoff * 2)
        self.log_throttled("verify.claude_refused", error=str(exc)[:160])

    def succeeded(self) -> None:
        if self.reason is not None:
            log.info("verify.claude_back", after=self.reason)
        self.reason, self.needs_probe, self._backoff = None, False, 5.0

    def log_throttled(self, event: str, **fields: Any) -> None:
        now = self.clock()
        if now - self._last_log >= LOG_EVERY:
            self._last_log = now
            log.warning(event, reason=self.reason, retry_in=round(max(0.0, self.until - now)), **fields)


# ---------------------------------------------------------------------- the call
@dataclass
class CallResult:
    verdict: Verdict | None
    usd: float
    ms: float
    usage: dict[str, int]
    stop_reason: str | None
    model: str


class ClaudeVerifier:
    def __init__(
        self, settings: Settings, client: Any | None = None, clock: Callable[[], float] = time.monotonic
    ):
        self.settings = settings
        self.model = settings.verify_model
        self.budget = Budget(settings.verify_max_usd_per_hour, clock)
        self.gate = Gate(clock)
        self.safety = default_filter()
        key = settings.anthropic_api_key
        if client is not None:
            self.client = client
        elif key and key.get_secret_value():
            self.client = AsyncAnthropic(
                api_key=key.get_secret_value(),
                timeout=anthropic.Timeout(settings.llm_timeout_seconds, connect=3.0),
                max_retries=2,
            )
        else:
            self.client = None

    @property
    def available(self) -> bool:
        return self.client is not None

    def _params(self, content: Any, max_tokens: int, schema: dict[str, Any] | None) -> dict[str, Any]:
        params: dict[str, Any] = {
            "model": self.model,
            "max_tokens": max_tokens,
            "system": INSTRUCTION,
            "messages": [{"role": "user", "content": content}],
            **_request_options(self.model),
        }
        if schema is not None:
            params["output_config"] = {
                **params.get("output_config", {}),
                "format": {"type": "json_schema", "schema": schema},
            }
        return params

    async def _create(self, params: dict[str, Any]) -> Any:
        assert self.client is not None
        # Haiku has no server-side refusal fallback; the bigger models get it like llm.py.
        if self.settings.claude_refusal_fallback and not self.model.startswith("claude-haiku"):
            return await self.client.beta.messages.create(
                **params, betas=[FALLBACK_BETA], fallbacks="default"
            )
        return await self.client.messages.create(**params)

    def _account(self, response: Any) -> tuple[dict[str, int], float, str]:
        u = getattr(response, "usage", None)
        usage = {
            "input": int(getattr(u, "input_tokens", 0) or 0),
            "output": int(getattr(u, "output_tokens", 0) or 0),
            "cache_read": int(getattr(u, "cache_read_input_tokens", 0) or 0),
            "cache_write": int(getattr(u, "cache_creation_input_tokens", 0) or 0),
        }
        model = str(getattr(response, "model", None) or self.model)
        usd = price_of(model, usage)
        self.budget.add(usd)
        for kind, count in usage.items():
            LLM_TOKENS.labels(model=model, kind=kind).inc(count)
        return usage, usd, model

    async def probe(self) -> bool:
        """One tiny call (a few tokens) to see whether the API answers again."""
        if self.client is None:
            return False
        try:
            async with asyncio.timeout(CALL_TIMEOUT):
                params = self._params("Say OK.", 8, None)
                params.pop("system")
                response = await self._create(params)
        except (TimeoutError, anthropic.APIError) as exc:
            self.gate.failed(exc)
            return False
        self._account(response)
        self.gate.succeeded()
        return True

    async def check(
        self, image_b64: str, width: int, height: int, numbered: Sequence[Numbered]
    ) -> CallResult | None:
        """Claude's verdict on one frame. None when no call was made (no key, budget used up,
        API refusing) or the call failed; failures close the gate, never raise."""
        if self.client is None:
            return None
        if not self.gate.open:
            if not self.gate.due():
                return None
            if self.gate.needs_probe and not await self.probe():
                return None
        if not self.budget.allowed():
            self.gate.log_throttled(
                "verify.over_budget",
                spent_last_hour=round(self.budget.last_hour(), 4),
                limit=self.settings.verify_max_usd_per_hour,
            )
            return None
        content = [
            {"type": "image", "source": {"type": "base64", "media_type": "image/jpeg", "data": image_b64}},
            {"type": "text", "text": user_text(numbered, width, height)},
        ]
        started = time.perf_counter()
        try:
            async with asyncio.timeout(CALL_TIMEOUT):
                response = await self._create(self._params(content, 900, SCHEMA))
        except (TimeoutError, anthropic.APIError) as exc:
            self.gate.failed(exc)
            return None
        self.gate.succeeded()
        usage, usd, model = self._account(response)
        ms = (time.perf_counter() - started) * 1000
        record_ai_usage(  # the admin panel's AI cost page (this process writes with its own settings)
            provider="anthropic",
            model=model,
            purpose="verify",
            input_tokens=usage["input"],
            output_tokens=usage["output"],
            cache_read_tokens=usage["cache_read"],
            cache_write_tokens=usage["cache_write"],
            latency_ms=ms,
            settings=self.settings if isinstance(self.client, AsyncAnthropic) else None,  # tests: no row
        )
        stop = getattr(response, "stop_reason", None)
        verdict = None
        if stop not in ("refusal", "max_tokens"):
            text = next((b.text for b in response.content if getattr(b, "type", None) == "text"), "")
            try:
                verdict = parse_verdict(json.loads(text), numbered, width, height, self.safety)
            except json.JSONDecodeError:
                log.warning("verify.bad_json", text=text[:200])
        else:
            log.info("verify.no_answer", stop_reason=stop)
        return CallResult(verdict, usd, ms, usage, stop, model)
