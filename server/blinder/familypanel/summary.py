""" "<Name>'s day": a short summary for the family, written by Claude once a day (late evening, the
family's time) and whenever the family asks for it.

Built ONLY from what the server keeps about the day: the questions (text and answers), the door and
danger alerts, the family notifications, the places visited (the location trail against the
family's places), how many messages went each way, and the minutes Blinder was in use (minutes with
a location fix, a question or a reply). Never from camera frames. The model is told not to guess,
and any sentence that still says "safe" (in English, French or Arabic) is removed; if nothing is
left, or Claude cannot be reached, a plain summary is written from the numbers instead.
"""

from __future__ import annotations

import inspect
import json
import os
import re
import uuid
from datetime import UTC, date, datetime, time, timedelta, timezone, tzinfo
from typing import Any
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from sqlalchemy import func, select
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.ext.asyncio import AsyncSession

from blinder import usage
from blinder.ask.llm import LLMRefused, LLMResult, LLMUnavailable
from blinder.db.models import (
    Alert,
    DailySummary,
    DangerAlert,
    FamilyMessage,
    FamilyNotification,
    FamilyPlace,
    PersonLocation,
    PersonProfile,
    Question,
    User,
)
from blinder.db.session import Database
from blinder.familypanel.geofence import Fix, Side, classify, distance_m
from blinder.logs import get_logger

log = get_logger(__name__)

LANGUAGES = {"en": "English", "fr": "French", "ar": "Arabic"}
MAX_QUESTIONS = 25
MAX_ANSWER_CHARS = 240
TEMPLATE_MODEL = "template"

# The family's time zone: the day starts at its midnight and the automatic summary is written in
# its late evening. One zone for the whole server (the course demo is in Beirut).
FAMILY_TIMEZONE = os.environ.get("FAMILY_TIMEZONE", "Asia/Beirut")
AUTO_SUMMARY_AT = time(21, 30)

_SAFE = re.compile(
    r"\b(?:safe|safely|safety|unsafe)\b|s[ée]curit[ée]|en s[ûu]ret[ée]|sain et sauf|saine et sauve"
    r"|آمن|بأمان|أمان|سالم",
    re.IGNORECASE,
)
_SENTENCE = re.compile(r"(?<=[.!?؟。])\s+")


def family_zone() -> tzinfo:
    try:
        return ZoneInfo(FAMILY_TIMEZONE)
    except (ZoneInfoNotFoundError, ValueError):
        return timezone(timedelta(hours=2), "UTC+2")


def today(now: datetime, zone: tzinfo | None = None) -> date:
    return now.astimezone(zone or family_zone()).date()


def day_bounds(day: date, zone: tzinfo | None = None) -> tuple[datetime, datetime]:
    zone = zone or family_zone()
    start = datetime.combine(day, time(0), zone)
    end = datetime.combine(day + timedelta(days=1), time(0), zone)
    return start.astimezone(UTC), end.astimezone(UTC)


def _clock(dt: datetime, zone: tzinfo) -> str:
    return dt.astimezone(zone).strftime("%H:%M")


# ---------------------------------------------------------------------- the facts
async def gather_facts(
    s: AsyncSession, person: User, day: date, zone: tzinfo | None = None
) -> dict[str, Any]:
    """Everything the summary may use about `person` on `day` (the family's calendar day)."""
    zone = zone or family_zone()
    start, end = day_bounds(day, zone)
    pid = person.id
    profile = await s.get(PersonProfile, pid)
    name = (profile.preferred_name if profile and profile.preferred_name else None) or (
        (person.name or "They").split()[0]
    )

    questions = (
        await s.execute(
            select(Question.asked_at, Question.question, Question.answer, Question.said_not_sure)
            .where(Question.user_id == pid, Question.asked_at >= start, Question.asked_at < end)
            .order_by(Question.asked_at)
        )
    ).all()
    door_alerts = (
        await s.execute(select(func.count()).where(Alert.user_id == pid, Alert.at >= start, Alert.at < end))
    ).scalar_one()
    dangers = (
        await s.execute(
            select(DangerAlert.created_at, DangerAlert.kind, DangerAlert.trigger, DangerAlert.status)
            .where(
                DangerAlert.person_user_id == pid,
                DangerAlert.created_at >= start,
                DangerAlert.created_at < end,
            )
            .order_by(DangerAlert.created_at)
        )
    ).all()
    notes = (
        await s.execute(
            select(FamilyNotification.created_at, FamilyNotification.kind, FamilyNotification.place_name)
            .where(
                FamilyNotification.person_user_id == pid,
                FamilyNotification.created_at >= start,
                FamilyNotification.created_at < end,
            )
            .order_by(FamilyNotification.created_at)
        )
    ).all()
    messages = (
        await s.execute(
            select(FamilyMessage.direction, FamilyMessage.created_at).where(
                FamilyMessage.person_user_id == pid,
                FamilyMessage.created_at >= start,
                FamilyMessage.created_at < end,
            )
        )
    ).all()
    fixes = [
        Fix(lat, lon, acc, at)
        for lat, lon, acc, at in (
            await s.execute(
                select(
                    PersonLocation.latitude,
                    PersonLocation.longitude,
                    PersonLocation.accuracy_m,
                    PersonLocation.recorded_at,
                )
                .where(
                    PersonLocation.person_user_id == pid,
                    PersonLocation.recorded_at >= start,
                    PersonLocation.recorded_at < end,
                )
                .order_by(PersonLocation.recorded_at)
            )
        ).all()
    ]
    places = (await s.execute(select(FamilyPlace).where(FamilyPlace.person_user_id == pid))).scalars().all()

    visited: list[dict[str, Any]] = []
    for place in places:
        inside = [
            f for f in fixes if classify(f, place.latitude, place.longitude, place.radius_m) is Side.INSIDE
        ]
        if inside:
            visited.append(
                {
                    "place": place.name,
                    "first_seen": _clock(inside[0].recorded_at, zone),
                    "last_seen": _clock(inside[-1].recorded_at, zone),
                }
            )
    visited.sort(key=lambda v: str(v["first_seen"]))

    active_minutes = {f.recorded_at.replace(second=0, microsecond=0) for f in fixes}
    active_minutes |= {q.asked_at.replace(second=0, microsecond=0) for q in questions}
    active_minutes |= {
        at.replace(second=0, microsecond=0) for direction, at in messages if direction == "from_person"
    }
    walked = _walked_m(fixes)
    to_person = sum(1 for direction, _ in messages if direction == "to_person")
    from_person = len(messages) - to_person

    stats: dict[str, Any] = {
        "questions": len(questions),
        "door_alerts": int(door_alerts or 0),
        "danger_alerts": len(dangers),
        "notifications": len(notes),
        "places_visited": [v["place"] for v in visited],
        "messages": len(messages),
        "messages_to_person": to_person,
        "messages_from_person": from_person,
        "minutes_active": len(active_minutes),
        "location_fixes": len(fixes),
        "distance_km": round(walked / 1000, 1) if walked >= 100 else 0.0,
    }
    if active_minutes:
        stats["first_active"] = _clock(min(active_minutes), zone)
        stats["last_active"] = _clock(max(active_minutes), zone)

    facts: dict[str, Any] = {
        "person": name,
        "day": day.isoformat(),
        "stats": stats,
        "questions": [
            {
                "time": _clock(q.asked_at, zone),
                "question": q.question,
                "answer": (q.answer or "")[:MAX_ANSWER_CHARS],
                "answer_was_unsure": bool(q.said_not_sure),
            }
            for q in questions[-MAX_QUESTIONS:]
        ],
        "danger_alerts": [
            {"time": _clock(at, zone), "kind": kind, "trigger": trigger, "status": status}
            for at, kind, trigger, status in dangers
        ],
        "family_notifications": [
            {"time": _clock(at, zone), "kind": kind, "place": place} for at, kind, place in notes
        ],
        "places_visited": visited,
    }
    return facts


def _walked_m(fixes: list[Fix]) -> float:
    """Distance between good consecutive fixes, ignoring moves smaller than their accuracy (jitter)."""
    total = 0.0
    prev: Fix | None = None
    for f in fixes:
        if f.accuracy_m is not None and f.accuracy_m > 50:
            continue
        if prev is not None:
            d = distance_m(prev.latitude, prev.longitude, f.latitude, f.longitude)
            if d > max(prev.accuracy_m or 10.0, f.accuracy_m or 10.0, 10.0):
                total += d
                prev = f
        else:
            prev = f
    return total


def has_activity(facts: dict[str, Any]) -> bool:
    st = facts["stats"]
    return bool(
        st["questions"]
        or st["danger_alerts"]
        or st["notifications"]
        or st["messages"]
        or st["location_fixes"]
    )


# ---------------------------------------------------------------------- the text
def system_prompt(name: str, language: str) -> str:
    lang = LANGUAGES.get(language, "English")
    return (
        "You write a short daily note for the family of a blind person who uses Blinder, an iPhone app "
        "that describes the world out loud and answers questions about what its camera saw. "
        f"Write 3 to 5 sentences in {lang} about {name}'s day, using ONLY the facts in the JSON you are "
        "given. Rules:\n"
        '- Never use the word "safe" or "safety" (or a translation of them), and never say or suggest '
        f"that {name} is safe, fine, well or out of danger.\n"
        "- Do not guess: no feelings, reasons, intentions, health, or anything else the facts do not "
        "state. Do not invent places, people, times or numbers.\n"
        "- If there was a danger alert, say so first, plainly, with its time and what happened after it "
        "(acknowledged by the family, or cancelled by the person).\n"
        "- Name places only as they are named in the facts. Times are the family's local time.\n"
        "- You may mention a few of the questions asked, briefly, in your own words.\n"
        "- If there is little or nothing, say that in one or two sentences.\n"
        "- No greeting, no sign-off, no lists, no markdown: plain sentences only."
    )


def strip_safe(text: str) -> str:
    """Remove every sentence that says "safe" (in any of the three languages)."""
    sentences = [x for x in _SENTENCE.split(text.strip()) if x and not _SAFE.search(x)]
    return " ".join(sentences).strip()


def template_summary(facts: dict[str, Any]) -> str:
    """A plain summary from the numbers alone (used when Claude cannot write one)."""
    name = facts["person"]
    st = facts["stats"]
    if not has_activity(facts):
        return f"Nothing was recorded for {name} on this day."
    parts: list[str] = []
    if st["danger_alerts"]:
        n = st["danger_alerts"]
        parts.append(f"There {'was' if n == 1 else 'were'} {n} danger alert{'' if n == 1 else 's'}.")
    if st["minutes_active"]:
        span = (
            f" between {st['first_active']} and {st['last_active']}"
            if st.get("first_active") and st["first_active"] != st["last_active"]
            else ""
        )
        parts.append(f"{name} used Blinder for about {st['minutes_active']} minutes{span}.")
    if st["questions"]:
        n = st["questions"]
        parts.append(f"{name} asked {n} question{'' if n == 1 else 's'}.")
    if st["places_visited"]:
        parts.append(f"Places visited: {', '.join(st['places_visited'])}.")
    if st["messages"]:
        parts.append(
            f"{st['messages_to_person']} message{'' if st['messages_to_person'] == 1 else 's'} sent to "
            f"{name}, {st['messages_from_person']} repl{'y' if st['messages_from_person'] == 1 else 'ies'}."
        )
    return " ".join(parts[:5])


async def _claude_text(
    llm: Any, model: str, facts: dict[str, Any], language: str, person_id: uuid.UUID
) -> tuple[str, str] | None:
    if llm is None or not getattr(llm, "available", False):
        return None
    result = LLMResult(model=model)
    account = usage.current_user.set(person_id)  # the AI cost row (admin panel) is this person's
    try:
        extra: dict[str, Any] = {}
        if "purpose" in inspect.signature(llm.produce_answer).parameters:
            extra["purpose"] = "daily_summary"  # the AI cost log's label, where the client has one
        await llm.produce_answer(
            model=model,
            system=system_prompt(facts["person"], language),
            content=[{"type": "text", "text": json.dumps(facts, ensure_ascii=False)}],
            sink=lambda _delta: None,
            result=result,
            max_tokens=500,
            **extra,
        )
    except (LLMUnavailable, LLMRefused) as exc:
        log.warning("family_panel.summary_llm_failed", error=str(exc)[:200])
        return None
    except Exception:  # never let the summary break the request or the loop
        log.exception("family_panel.summary_llm_error")
        return None
    finally:
        usage.current_user.reset(account)
    text = strip_safe(result.text)
    if not text:
        return None
    return text, result.model or model


async def write_summary(
    db: Database,
    llm: Any,
    model: str,
    person_id: uuid.UUID,
    day: date,
    language: str | None,
    now: datetime,
) -> DailySummary:
    """Write (or rewrite) the summary of `person_id`'s `day` and store it."""
    zone = family_zone()
    async with db.session() as s:
        person = await s.get(User, person_id)
        if person is None:
            raise LookupError("no such person")
        lang = language if language in LANGUAGES else None
        if lang is None:
            profile = await s.get(PersonProfile, person_id)
            languages = list(profile.languages or []) if profile else []
            lang = next((x for x in languages if x in LANGUAGES), "en")
        facts = await gather_facts(s, person, day, zone)

    written = await _claude_text(llm, model, facts, lang, person_id) if has_activity(facts) else None
    if written is None:
        text, used, lang = template_summary(facts), TEMPLATE_MODEL, "en"
    else:
        text, used = written
    stats = facts["stats"]
    values = {"summary": text, "stats": stats, "language": lang, "model": used, "generated_at": now}
    async with db.session() as s:
        await s.execute(
            pg_insert(DailySummary)
            .values(person_user_id=person_id, day=day, **values)
            .on_conflict_do_update(
                index_elements=[DailySummary.person_user_id, DailySummary.day], set_=values
            )
        )
    log.info("family_panel.summary_written", person_id=str(person_id), day=day.isoformat(), model=used)
    return DailySummary(person_user_id=person_id, day=day, **values)
