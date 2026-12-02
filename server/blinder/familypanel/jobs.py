"""The family panel's scheduled work.

`family_panel_loop` runs inside the API process (started in api/app.py, next to the other
background tasks): every CHECK_EVERY it writes "phone offline" notifications, and from
AUTO_SUMMARY_AT (the family's evening) it writes the day's summary for every person with a family
and some activity that day, once (the family can still ask for a new one on the website).

`family_panel_retention` is the cleanup job's part (called from cleanup/retention.py): locations
after 48 hours, notifications, messages and summaries after 30 days.
"""

from __future__ import annotations

import asyncio
import time as clock
import uuid
from datetime import UTC, date, datetime

from sqlalchemy import and_, exists, or_, select

from blinder.db.models import (
    CareLink,
    DailySummary,
    FamilyMessage,
    FamilyNotification,
    PersonLocation,
    Question,
    User,
)
from blinder.db.session import Database
from blinder.familypanel import service
from blinder.familypanel.summary import AUTO_SUMMARY_AT, day_bounds, family_zone, today, write_summary
from blinder.logs import get_logger

log = get_logger(__name__)

CHECK_EVERY = 30.0  # seconds
# After the API starts, wait this long before announcing silent phones: while the server was down
# the phones could not report, and they report again within a minute of it coming back.
STARTUP_GRACE = 180.0
MAX_SUMMARIES_PER_RUN = 10
RETENTION_EVERY = 600.0  # seconds between two family-panel sweeps of the cleanup job

_last_retention = 0.0


async def people_due_a_summary(db: Database, now: datetime) -> list[tuple[uuid.UUID, date]]:
    """(person id, day) for people with a family member, some activity today and no summary yet."""
    day = today(now)
    start, end = day_bounds(day)
    pid = User.id
    activity = or_(
        exists().where(
            PersonLocation.person_user_id == pid,
            PersonLocation.recorded_at >= start,
            PersonLocation.recorded_at < end,
        ),
        exists().where(Question.user_id == pid, Question.asked_at >= start, Question.asked_at < end),
        exists().where(
            FamilyMessage.person_user_id == pid,
            FamilyMessage.created_at >= start,
            FamilyMessage.created_at < end,
        ),
        exists().where(
            FamilyNotification.person_user_id == pid,
            FamilyNotification.created_at >= start,
            FamilyNotification.created_at < end,
        ),
    )
    async with db.session() as s:
        rows = (
            await s.execute(
                select(User.id)
                .where(
                    User.role == "person",
                    User.disabled_at.is_(None),
                    exists().where(CareLink.person_user_id == pid),
                    ~exists().where(and_(DailySummary.person_user_id == pid, DailySummary.day == day)),
                    activity,
                )
                .limit(MAX_SUMMARIES_PER_RUN)
            )
        ).all()
    return [(r[0], day) for r in rows]


async def write_due_summaries(db: Database, llm: object, model: str, now: datetime) -> int:
    if now.astimezone(family_zone()).time() < AUTO_SUMMARY_AT:
        return 0
    written = 0
    for person_id, day in await people_due_a_summary(db, now):
        await write_summary(db, llm, model, person_id, day, None, now)
        written += 1
    return written


async def family_panel_loop(db: Database, llm: object, model: str) -> None:
    started = clock.monotonic()
    while True:
        await asyncio.sleep(CHECK_EVERY)
        now = datetime.now(UTC)
        if clock.monotonic() - started >= STARTUP_GRACE:
            try:
                await service.check_offline(db, now)
            except asyncio.CancelledError:
                raise
            except Exception:
                log.exception("family_panel.offline_check_failed")
        try:
            await write_due_summaries(db, llm, model, now)
        except asyncio.CancelledError:
            raise
        except Exception:
            log.exception("family_panel.auto_summary_failed")


async def family_panel_retention(db: Database, now: datetime | None = None, *, force: bool = False) -> None:
    """The cleanup job's family-panel sweep (at most every RETENTION_EVERY; errors are logged)."""
    global _last_retention
    if not force and clock.monotonic() - _last_retention < RETENTION_EVERY and _last_retention:
        return
    _last_retention = clock.monotonic()
    try:
        await service.delete_old_rows(db, now or datetime.now(UTC))
    except Exception:
        log.exception("cleanup.family_panel_failed")
