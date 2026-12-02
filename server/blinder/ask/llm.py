"""Claude through the official Anthropic Python SDK.

- Main answers: claude-sonnet-5-5, streamed, thinking off (`between_tools`), low effort:
  a 1–2 sentence description does not need deliberation, and speed matters most.
- Hard / repeated questions: claude-opus-5-5 at low effort (thinking cannot be turned off there).
- Small helper tasks (time words, language): claude-haiku-5-5 with JSON structured output.
- The fixed system prompt is cached (cache_control), so repeated questions pay ~10% for it.
- Server-side refusal fallback ("default") is on: if a model's safety classifier declines,
  the API retries on Anthropic's recommended fallback model inside the same call.
- Retries: the SDK retries connection errors, 429 and 5xx with backoff (max_retries=2);
  we add a first-token timeout and an overall timeout, and the pipeline speaks a short
  apology if everything fails.
"""

from __future__ import annotations

import asyncio
import json
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Any

import anthropic
from anthropic import AsyncAnthropic

from blinder.config import Settings
from blinder.logs import get_logger
from blinder.metrics import LLM_TOKENS
from blinder.usage import record_ai_usage

log = get_logger(__name__)

FALLBACK_BETA = "server-side-fallback-2026-07-01"


class LLMUnavailable(RuntimeError):
    """No key, timeout, network or API failure: the caller answers with a spoken apology."""


class LLMRefused(RuntimeError):
    """The model (and its fallback) declined. The caller answers "I'm not sure"."""


@dataclass
class LLMResult:
    model: str
    text: str = ""
    stop_reason: str | None = None
    first_token_ms: float | None = None
    total_ms: float | None = None
    usage: dict[str, int] = field(default_factory=dict)


def _request_options(model: str) -> dict[str, Any]:
    """Thinking/effort settings per model family (each family accepts different values)."""
    if model.startswith("claude-sonnet-5-5"):
        return {"thinking": {"type": "between_tools"}, "output_config": {"effort": "low"}}
    if model.startswith("claude-opus"):
        return {"output_config": {"effort": "low"}}
    if model.startswith("claude-haiku"):
        return {"thinking": {"type": "disabled"}, "output_config": {"effort": "low"}}
    return {}


class ClaudeClient:
    def __init__(self, settings: Settings) -> None:
        self.settings = settings
        key = settings.anthropic_api_key
        self.client: AsyncAnthropic | None = (
            AsyncAnthropic(
                api_key=key.get_secret_value(),
                timeout=anthropic.Timeout(settings.llm_timeout_seconds, connect=3.0),
                max_retries=2,
            )
            if key and key.get_secret_value()
            else None
        )

    @property
    def available(self) -> bool:
        return self.client is not None

    async def produce_answer(
        self,
        *,
        model: str,
        system: str,
        content: list[dict[str, Any]],
        sink: Callable[[str], None],
        result: LLMResult,
        max_tokens: int = 400,
        purpose: str = "answer",
        history: list[dict[str, Any]] | None = None,
    ) -> None:
        """Stream Claude's answer, calling `sink(delta)` for every text delta. `history`: earlier
        user/assistant turns of this conversation (person mode), before the question.

        Runs as its own task (the pipeline reads deltas from a queue), so the timeouts
        below only ever cancel this coroutine, never the code that is speaking.
        """
        if self.client is None:
            raise LLMUnavailable("ANTHROPIC_API_KEY is not set")

        params: dict[str, Any] = {
            "model": model,
            "max_tokens": max_tokens,
            "system": [{"type": "text", "text": system, "cache_control": {"type": "ephemeral"}}],
            "messages": [*(history or []), {"role": "user", "content": content}],
            **_request_options(model),
        }
        started = time.perf_counter()

        def failed() -> None:  # a failed call is logged too (admin panel, AI cost)
            record_ai_usage(
                provider="anthropic",
                model=model,
                purpose=purpose,
                latency_ms=(time.perf_counter() - started) * 1000,
                ok=False,
            )

        try:
            async with asyncio.timeout(self.settings.llm_timeout_seconds):
                try:
                    await self._stream(params, sink, result, started, purpose=purpose)
                except anthropic.BadRequestError as exc:
                    if result.text:
                        raise
                    # Defensive: if this API version rejects an optional setting, retry once without them.
                    log.warning("llm.bad_request_retry_plain", error=str(exc)[:300])
                    plain = {k: v for k, v in params.items() if k not in ("thinking", "output_config")}
                    await self._stream(plain, sink, result, started, use_fallback=False, purpose=purpose)
        except TimeoutError as exc:
            failed()
            raise LLMUnavailable("Claude timed out") from exc
        except anthropic.APIConnectionError as exc:
            failed()
            raise LLMUnavailable(f"network error: {exc}") from exc
        except anthropic.RateLimitError as exc:
            failed()
            raise LLMUnavailable("rate limited") from exc
        except anthropic.APIStatusError as exc:
            failed()
            raise LLMUnavailable(f"API error {exc.status_code}") from exc

    async def _stream(
        self,
        params: dict[str, Any],
        sink: Callable[[str], None],
        result: LLMResult,
        started: float,
        use_fallback: bool = True,
        purpose: str = "answer",
    ) -> None:
        assert self.client is not None
        if use_fallback and self.settings.claude_refusal_fallback:
            stream_cm: Any = self.client.beta.messages.stream(
                **params, betas=[FALLBACK_BETA], fallbacks="default"
            )
        else:
            stream_cm = self.client.messages.stream(**params)
        async with stream_cm as stream:
            text_iter = stream.text_stream.__aiter__()
            # The first token gets its own, shorter deadline: a stuck request should fail fast.
            try:
                async with asyncio.timeout(self.settings.llm_first_token_timeout_seconds):
                    delta = await text_iter.__anext__()
            except StopAsyncIteration:
                delta = None
            if delta is not None:
                result.first_token_ms = (time.perf_counter() - started) * 1000
                result.text += delta
                sink(delta)
                async for delta in text_iter:
                    result.text += delta
                    sink(delta)
            final = await stream.get_final_message()

        result.total_ms = (time.perf_counter() - started) * 1000
        result.stop_reason = final.stop_reason
        result.model = getattr(final, "model", None) or params["model"]
        usage = final.usage
        result.usage = {
            "input": int(usage.input_tokens or 0),
            "output": int(usage.output_tokens or 0),
            "cache_read": int(getattr(usage, "cache_read_input_tokens", 0) or 0),
            "cache_write": int(getattr(usage, "cache_creation_input_tokens", 0) or 0),
        }
        for kind, count in result.usage.items():
            LLM_TOKENS.labels(model=result.model, kind=kind).inc(count)
        record_ai_usage(  # what it cost (admin panel); a refusal is billed too
            provider="anthropic",
            model=result.model,
            purpose=purpose,
            input_tokens=result.usage["input"],
            output_tokens=result.usage["output"],
            cache_read_tokens=result.usage["cache_read"],
            cache_write_tokens=result.usage["cache_write"],
            latency_ms=result.total_ms,
        )
        if final.stop_reason == "refusal":
            raise LLMRefused(str(getattr(final, "stop_details", "")))

    async def json_task(
        self,
        *,
        instruction: str,
        user_text: str,
        schema: dict[str, Any],
        max_tokens: int = 200,
        image_b64: str | None = None,
        time_limit: float = 4.0,
        purpose: str = "understand",
    ) -> dict[str, Any] | None:
        """Small structured task on the fast model (Haiku), optionally about one JPEG image.
        Returns None on any failure (callers carry on without it)."""
        if self.client is None:
            return None
        content: str | list[dict[str, Any]] = user_text
        if image_b64 is not None:
            content = [
                {
                    "type": "image",
                    "source": {"type": "base64", "media_type": "image/jpeg", "data": image_b64},
                },
                {"type": "text", "text": user_text},
            ]
        params: dict[str, Any] = {
            "model": self.settings.claude_model_fast,
            "max_tokens": max_tokens,
            # The instructions never change, so they are cached (cheaper and faster every 5 s).
            "system": [{"type": "text", "text": instruction, "cache_control": {"type": "ephemeral"}}],
            "messages": [{"role": "user", "content": content}],
            **_request_options(self.settings.claude_model_fast),
        }
        params["output_config"] = {
            **params.get("output_config", {}),
            "format": {"type": "json_schema", "schema": schema},
        }
        started = time.perf_counter()
        try:
            async with asyncio.timeout(time_limit):
                response = await self.client.messages.create(**params)
        except (TimeoutError, anthropic.APIError) as exc:
            log.warning("llm.json_task_failed", error=str(exc)[:200])
            record_ai_usage(
                provider="anthropic",
                model=params["model"],
                purpose=purpose,
                latency_ms=(time.perf_counter() - started) * 1000,
                ok=False,
            )
            return None
        usage = response.usage
        record_ai_usage(
            provider="anthropic",
            model=getattr(response, "model", None) or params["model"],
            purpose=purpose,
            input_tokens=int(usage.input_tokens or 0),
            output_tokens=int(usage.output_tokens or 0),
            cache_read_tokens=int(getattr(usage, "cache_read_input_tokens", 0) or 0),
            cache_write_tokens=int(getattr(usage, "cache_creation_input_tokens", 0) or 0),
            latency_ms=(time.perf_counter() - started) * 1000,
        )
        text = next((b.text for b in response.content if b.type == "text"), "")
        try:
            data = json.loads(text)
        except json.JSONDecodeError:
            return None
        return data if isinstance(data, dict) else None
