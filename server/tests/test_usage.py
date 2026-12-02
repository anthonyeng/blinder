"""AI cost logging (blinder/usage.py): prices from the config table, and a call that can never
fail or slow down the caller."""

from __future__ import annotations

from decimal import Decimal
from typing import Any

import pytest

from blinder import usage
from blinder.config import Settings


def test_claude_calls_are_priced_per_million_tokens(settings: Settings) -> None:
    cost = usage.cost_usd(
        settings,
        "anthropic",
        "claude-sonnet-5-5",
        input_tokens=1_000_000,
        output_tokens=100_000,
        cache_read_tokens=2_000_000,
        cache_write_tokens=1_000_000,
    )
    assert cost == Decimal("2.00") + Decimal("1.00") + Decimal("0.20") + Decimal("2.50")
    opus = usage.cost_usd(settings, "anthropic", "claude-opus-5-5", input_tokens=1000, output_tokens=1000)
    assert opus == Decimal("0.024")
    haiku = usage.cost_usd(settings, "anthropic", "claude-haiku-5-5", input_tokens=10_000, output_tokens=200)
    assert haiku == Decimal("0.001100")


def test_a_suffixed_model_id_uses_its_base_price_and_unknown_models_cost_nothing(settings: Settings) -> None:
    dated = usage.cost_usd(settings, "anthropic", "claude-haiku-5-5-20261101", input_tokens=1_000_000)
    assert dated == Decimal("0.10")
    assert usage.cost_usd(settings, "anthropic", "some-future-model", input_tokens=10**9) == 0
    assert usage.cost_usd(settings, "anthropic", None, input_tokens=10) == 0


def test_elevenlabs_free_plan_costs_nothing_but_the_price_is_configurable(settings: Settings) -> None:
    assert usage.cost_usd(settings, "elevenlabs", "eleven_flash_v2_5", characters=5000) == 0
    paid = settings.model_copy(update={"elevenlabs_usd_per_1k_characters": 0.30})
    assert usage.cost_usd(paid, "elevenlabs", "eleven_flash_v2_5", characters=5000) == Decimal("1.5")


def test_the_price_table_can_come_from_the_environment(monkeypatch: Any) -> None:
    monkeypatch.setenv("AI_PRICES", '{"claude-sonnet-5-5": {"input": 1, "output": 1}}')
    conf = Settings(_env_file=None)  # type: ignore[call-arg]
    assert conf.ai_prices == {"claude-sonnet-5-5": {"input": 1.0, "output": 1.0}}


async def test_recording_without_a_database_is_a_silent_no_op() -> None:
    usage.configure(None)
    usage.record_ai_usage(provider="anthropic", model="claude-sonnet-5-5", purpose="answer", input_tokens=5)
    await usage.drain()
    assert not usage._pending


async def test_a_broken_database_never_reaches_the_caller(settings: Settings) -> None:
    class Broken:
        def session(self) -> Any:
            raise RuntimeError("database is down")

    usage.record_ai_usage(
        provider="elevenlabs",
        model="m",
        purpose="tts",
        characters=10,
        db=Broken(),
        settings=settings,  # type: ignore[arg-type]
    )
    await usage.drain()  # the write failed, was logged, and nothing was raised
    assert not usage._pending


@pytest.mark.integration
async def test_claude_and_elevenlabs_calls_land_in_ai_usage(settings: Settings, db: Any) -> None:
    """The real clients (with their HTTP faked) log what each call used and cost."""
    import httpx
    import httpx2
    from anthropic import AsyncAnthropic
    from sqlalchemy import select

    from blinder.ask.llm import ClaudeClient
    from blinder.db.models import AiUsage
    from blinder.tts.elevenlabs import ElevenLabs

    def claude(request: httpx2.Request) -> httpx2.Response:
        return httpx2.Response(
            200,
            json={
                "id": "msg_1",
                "type": "message",
                "role": "assistant",
                "model": "claude-haiku-5-5",
                "content": [{"type": "text", "text": '{"ok": true}'}],
                "stop_reason": "end_turn",
                "stop_sequence": None,
                "usage": {
                    "input_tokens": 1000,
                    "output_tokens": 20,
                    "cache_read_input_tokens": 4000,
                    "cache_creation_input_tokens": 0,
                },
            },
        )

    def eleven(request: httpx.Request) -> httpx.Response:
        if request.url.path.startswith("/v1/text-to-speech"):
            return httpx.Response(200, content=b"\x01\x00" * 100)
        return httpx.Response(
            200, json={"text": "hello", "words": [{"text": "hello", "start": 0.1, "end": 1.5}]}
        )

    usage.configure(db, settings)
    try:
        llm = ClaudeClient(settings)
        llm.client = AsyncAnthropic(
            api_key="test", http_client=httpx2.AsyncClient(transport=httpx2.MockTransport(claude))
        )
        assert await llm.json_task(instruction="x", user_text="y", schema={"type": "object"}) == {"ok": True}

        tts = ElevenLabs(settings)
        tts._http = httpx.AsyncClient(
            base_url="https://api.elevenlabs.io", transport=httpx.MockTransport(eleven)
        )
        assert len(await tts.synthesize("Door ahead.", "en")) == 200
        assert await tts.transcribe(b"audio", "q.m4a", "audio/mp4", "en") == "hello"
        await usage.drain()
    finally:
        usage.configure(None)

    async with db.session() as s:
        rows = {r.purpose: r for r in (await s.execute(select(AiUsage))).scalars()}
    assert set(rows) == {"understand", "tts", "stt"}
    claude_row = rows["understand"]
    assert claude_row.provider == "anthropic" and claude_row.model == "claude-haiku-5-5"
    assert claude_row.input_tokens == 5000 and claude_row.output_tokens == 20
    assert claude_row.cost_usd == Decimal("0.000150")  # 1000 x $0.10 + 4000 x $0.01 + 20 x $0.50 per 1M
    assert rows["tts"].characters == len("Door ahead.") and rows["tts"].ok is True
    assert rows["stt"].audio_seconds == pytest.approx(1.5)


@pytest.mark.integration
async def test_a_process_without_configure_writes_with_its_own_settings(settings: Settings, db: Any) -> None:
    """The live verifier runs in its own process: its rows go to the database in its settings."""
    from sqlalchemy import select

    from blinder.db.models import AiUsage

    usage.configure(None)
    usage.record_ai_usage(
        provider="anthropic", model="claude-haiku-5-5", purpose="verify", input_tokens=10, settings=settings
    )
    await usage.drain()
    async with db.session() as s:
        rows = (await s.execute(select(AiUsage))).scalars().all()
    assert [(r.purpose, r.input_tokens) for r in rows] == [("verify", 10)]
