"""AI cost logging (blinder/usage.py): prices from the config table, and a call that can never
fail or slow down the caller."""

from __future__ import annotations

from decimal import Decimal
from typing import Any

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
