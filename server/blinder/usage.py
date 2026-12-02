"""What the paid AI calls cost: one `ai_usage` row per Claude, ElevenLabs or Gemini call.

`record_ai_usage(...)` never fails and never waits: it prices the call from the price table in
config (`AI_PRICES`, USD per million tokens; ElevenLabs per 1,000 characters, free plan = $0) and
writes the row in a background task. Any error is logged and dropped, so a broken database never
breaks an answer. The admin panel (/admin, AI cost) reads the rows; the cleanup job deletes them
after AI_USAGE_DAYS (and the admin audit log after ADMIN_AUDIT_DAYS).

Where the row goes: the database the API configured at start (`configure(db)`), else the one in
the `settings` passed by the caller (the live verifier runs in its own process), else nowhere.
Which account: `user_id`, else the account of the request being served (`current_user`, set by
/api/ask and /api/stt), else none.
"""

from __future__ import annotations

import asyncio
import uuid
from contextvars import ContextVar
from datetime import datetime, timedelta
from decimal import Decimal
from typing import Any, Literal

from sqlalchemy import delete

from blinder.config import Settings, get_settings
from blinder.db.models import AdminAudit, AiUsage
from blinder.db.session import Database
from blinder.logs import get_logger

log = get_logger(__name__)

Provider = Literal["anthropic", "elevenlabs", "gemini"]

AI_USAGE_DAYS = 90
ADMIN_AUDIT_DAYS = 180

# The account whose request is being served (set by /api/ask and /api/stt; tasks inherit it).
current_user: ContextVar[uuid.UUID | None] = ContextVar("blinder_usage_user", default=None)

_db: Database | None = None
_settings: Settings | None = None
_pending: set[asyncio.Task[None]] = set()


def configure(db: Database | None, settings: Settings | None = None) -> None:
    """The API's database and settings (called at start; None at shutdown)."""
    global _db, _settings
    _db = db
    _settings = settings


async def drain(wait_seconds: float = 2.0) -> None:
    """Wait (briefly) for the rows still being written, e.g. before the database closes."""
    if _pending:
        await asyncio.wait(list(_pending), timeout=wait_seconds)


def price_per_million(settings: Settings, model: str | None) -> dict[str, float] | None:
    """The price row for a model id; a dated or suffixed id ("claude-haiku-5-5-...") matches its base."""
    if not model:
        return None
    table = settings.ai_prices
    if model in table:
        return table[model]
    for name in sorted(table, key=len, reverse=True):
        if model.startswith(name):
            return table[name]
    return None


def cost_usd(
    settings: Settings,
    provider: str,
    model: str | None,
    *,
    input_tokens: int | None = None,
    output_tokens: int | None = None,
    cache_read_tokens: int | None = None,
    cache_write_tokens: int | None = None,
    characters: int | None = None,
) -> Decimal:
    """What one call cost in USD (6 decimals). Unknown models cost 0 and are logged once per call."""
    if provider == "elevenlabs":
        per_1k = Decimal(str(settings.elevenlabs_usd_per_1k_characters))
        return (per_1k * Decimal(characters or 0) / 1000).quantize(Decimal("0.000001"))
    prices = price_per_million(settings, model)
    if prices is None:
        log.warning("usage.no_price", provider=provider, model=model)
        return Decimal(0)
    total = (
        prices.get("input", 0.0) * (input_tokens or 0)
        + prices.get("output", 0.0) * (output_tokens or 0)
        + prices.get("cache_read", 0.0) * (cache_read_tokens or 0)
        + prices.get("cache_write", 0.0) * (cache_write_tokens or 0)
    ) / 1_000_000
    return Decimal(str(total)).quantize(Decimal("0.000001"))


def record_ai_usage(
    *,
    provider: Provider,
    model: str | None,
    purpose: str,
    user_id: uuid.UUID | None = None,
    input_tokens: int | None = None,
    output_tokens: int | None = None,
    cache_read_tokens: int | None = None,
    cache_write_tokens: int | None = None,
    characters: int | None = None,
    audio_seconds: float | None = None,
    latency_ms: float | None = None,
    ok: bool = True,
    settings: Settings | None = None,
    db: Database | None = None,
) -> None:
    """Log one paid AI call. Returns at once; never raises.

    `input_tokens` is what the call was billed for as fresh input; cache reads and writes are
    priced at their own rates and added to `input_tokens` in the row (the row keeps one input
    count), so the admin panel's token totals match Anthropic's console."""
    try:
        target = db or _db or _lazy_db(settings)
        if target is None:
            return
        conf = settings or _settings or get_settings()
        cost = cost_usd(
            conf,
            provider,
            model,
            input_tokens=input_tokens,
            output_tokens=output_tokens,
            cache_read_tokens=cache_read_tokens,
            cache_write_tokens=cache_write_tokens,
            characters=characters,
        )
        tokens_in = None
        if input_tokens is not None or cache_read_tokens or cache_write_tokens:
            tokens_in = (input_tokens or 0) + (cache_read_tokens or 0) + (cache_write_tokens or 0)
        row = {
            "provider": provider,
            "model": model[:64] if model else None,
            "purpose": purpose[:24],
            "user_id": user_id or current_user.get(),
            "input_tokens": tokens_in,
            "output_tokens": output_tokens,
            "characters": characters,
            "audio_seconds": audio_seconds,
            "cost_usd": cost,
            "latency_ms": round(latency_ms) if latency_ms is not None else None,
            "ok": ok,
        }
        task = asyncio.get_running_loop().create_task(_write(target, row))
    except Exception:
        log.exception("usage.record_failed", provider=provider, purpose=purpose)
        return
    _pending.add(task)
    task.add_done_callback(_pending.discard)


def _lazy_db(settings: Settings | None) -> Database | None:
    """For a process that did not call configure() (only when it passed settings): a one-row
    engine, opened and closed by the write itself, so no connection outlives the call."""
    if settings is None:
        return None
    return _OneShot(settings.database_url)


class _OneShot(Database):
    def __init__(self, url: str) -> None:
        super().__init__(url, pool_size=1)


async def _write(db: Database, row: dict[str, Any]) -> None:
    try:
        await _insert(db, row)
    except Exception as exc:
        # e.g. the account was deleted a moment ago (foreign key): keep the cost, drop the account
        if row.get("user_id") is not None and "foreign key" in str(exc).lower():
            row = {**row, "user_id": None}
            try:
                await _insert(db, row)
                return
            except Exception as again:
                exc = again
        log.warning("usage.write_failed", error=str(exc)[:200], provider=row.get("provider"))
    finally:
        if isinstance(db, _OneShot):
            await db.close()


async def _insert(db: Database, row: dict[str, Any]) -> None:
    async with db.session() as s:
        s.add(AiUsage(**row))


async def delete_old_rows(db: Database, now: datetime) -> tuple[int, int]:
    """Retention: AI usage after AI_USAGE_DAYS, admin audit after ADMIN_AUDIT_DAYS.
    Returns (usage rows, audit rows) deleted."""
    async with db.session() as s:
        usage = await s.execute(delete(AiUsage).where(AiUsage.at < now - timedelta(days=AI_USAGE_DAYS)))
        audit = await s.execute(
            delete(AdminAudit).where(AdminAudit.at < now - timedelta(days=ADMIN_AUDIT_DAYS))
        )
    removed = (int(getattr(usage, "rowcount", 0) or 0), int(getattr(audit, "rowcount", 0) or 0))
    if any(removed):
        log.info("cleanup.admin_rows", ai_usage=removed[0], admin_audit=removed[1])
    return removed
