"""Database tables (SQLAlchemy 2, typed ORM). The schema itself is created by Alembic migrations."""

from __future__ import annotations

import uuid
from datetime import date, datetime
from decimal import Decimal
from typing import Any

from sqlalchemy import (
    ARRAY,
    REAL,
    BigInteger,
    Boolean,
    CheckConstraint,
    Computed,
    Date,
    DateTime,
    Float,
    ForeignKey,
    Identity,
    Index,
    Integer,
    Numeric,
    String,
    Text,
    UniqueConstraint,
    func,
    text,
    true,
)
from sqlalchemy.dialects.postgresql import JSONB, TSVECTOR, UUID
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column


class Base(DeclarativeBase):
    pass


class Frame(Base):
    """One kept camera frame. The image lives in MinIO (image_key), its vector in Qdrant (same id)."""

    __tablename__ = "frames"

    id: Mapped[uuid.UUID] = mapped_column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    # The account whose phone filmed it: searches and answers never cross accounts.
    user_id: Mapped[uuid.UUID | None] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE")
    )
    session_id: Mapped[str] = mapped_column(String(96), index=True)
    captured_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True)
    image_key: Mapped[str] = mapped_column(String(256))
    width: Mapped[int] = mapped_column(Integer)
    height: Mapped[int] = mapped_column(Integer)

    # OCR worker
    ocr_text: Mapped[str] = mapped_column(Text, default="", server_default="")
    ocr_confidence: Mapped[float | None] = mapped_column(Float)
    ocr_lines: Mapped[list[dict[str, Any]]] = mapped_column(JSONB, default=list, server_default="[]")
    # Generated column for full-text search (multilingual "blinder_multi" config: simple + unaccent)
    ocr_tsv: Mapped[Any] = mapped_column(
        TSVECTOR, Computed("to_tsvector('blinder_multi'::regconfig, coalesce(ocr_text, ''))", persisted=True)
    )

    # Object worker: [{"label", "confidence", "box": [x1, y1, x2, y2] normalized}]
    objects: Mapped[list[dict[str, Any]]] = mapped_column(JSONB, default=list, server_default="[]")

    # Frame-picker scores (OpenCV, server side)
    sharpness: Mapped[float] = mapped_column(Float)
    brightness: Mapped[float] = mapped_column(Float)
    novelty: Mapped[float] = mapped_column(Float)
    informativeness: Mapped[float] = mapped_column(Float, default=0.0, server_default="0")
    enhanced: Mapped[bool] = mapped_column(Boolean, default=False, server_default="false")
    faces_blurred: Mapped[int] = mapped_column(Integer, default=0, server_default="0")
    # Scores sent by the phone's Metal filter (optional)
    phone_scores: Mapped[dict[str, Any] | None] = mapped_column(JSONB)

    # Which workers are done; the last one to finish publishes frames.ready
    ocr_done: Mapped[bool] = mapped_column(Boolean, default=False, server_default="false")
    objects_done: Mapped[bool] = mapped_column(Boolean, default=False, server_default="false")
    embed_done: Mapped[bool] = mapped_column(Boolean, default=False, server_default="false")
    ready_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())

    __table_args__ = (
        Index("ix_frames_user_time", "user_id", "captured_at"),
        Index("ix_frames_ocr_tsv", "ocr_tsv", postgresql_using="gin"),
        Index(
            "ix_frames_ocr_text_trgm",
            "ocr_text",
            postgresql_using="gin",
            postgresql_ops={"ocr_text": "gin_trgm_ops"},
        ),
    )


class User(Base):
    """An account. People sign in with Apple, or with an email and a password (stored as a scrypt hash).

    `plan` is reserved for payments (added later): "free" for everyone until then.
    """

    __tablename__ = "users"

    id: Mapped[uuid.UUID] = mapped_column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    email: Mapped[str | None] = mapped_column(String(254), unique=True)  # always lowercased
    password_hash: Mapped[str | None] = mapped_column(String(255))  # None = Apple sign-in only
    apple_sub: Mapped[str | None] = mapped_column(String(255), unique=True)  # Apple's stable user id
    name: Mapped[str | None] = mapped_column(String(120))
    plan: Mapped[str] = mapped_column(String(32), default="free", server_default="free")
    # "person": the blind user, signs in on the iPhone. "family": signs in on the website and sets
    # up and pays for the person they help (care_links).
    role: Mapped[str] = mapped_column(String(16), default="person", server_default="person")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    last_login_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    disabled_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class CareLink(Base):
    """A family member who looks after a blind person (many to many)."""

    __tablename__ = "care_links"

    family_user_id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), primary_key=True
    )
    person_user_id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), primary_key=True, index=True
    )
    relationship: Mapped[str | None] = mapped_column(String(32))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())


class Subscription(Base):
    """The plan for one blind person, paid by a family member.

    The demo checkout never charges: it keeps only the card brand and last four digits (`demo`).
    """

    __tablename__ = "subscriptions"

    id: Mapped[uuid.UUID] = mapped_column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    person_user_id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), unique=True
    )
    payer_user_id: Mapped[uuid.UUID | None] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="SET NULL"), index=True
    )
    plan: Mapped[str] = mapped_column(String(32), default="sighter_plus", server_default="sighter_plus")
    status: Mapped[str] = mapped_column(String(16))  # trialing | active | past_due | canceled
    price_cents: Mapped[int] = mapped_column(Integer, default=999, server_default="999")
    currency: Mapped[str] = mapped_column(String(3), default="usd", server_default="usd")
    trial_ends_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    current_period_end: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    card_brand: Mapped[str | None] = mapped_column(String(16))
    card_last4: Mapped[str | None] = mapped_column(String(4))
    demo: Mapped[bool] = mapped_column(Boolean, default=True, server_default="true")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    canceled_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class PersonProfile(Base):
    """The setup survey about a blind person. Blinder reads it to personalise what it says."""

    __tablename__ = "person_profiles"

    person_user_id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), primary_key=True
    )
    preferred_name: Mapped[str | None] = mapped_column(String(80))
    vision: Mapped[str | None] = mapped_column(String(16))  # no_light | light_only | low_vision
    mobility_aid: Mapped[str | None] = mapped_column(String(16))  # white_cane | guide_dog | both | none
    languages: Mapped[list[str]] = mapped_column(
        ARRAY(String(8)), default=lambda: ["en"], server_default="{en}"
    )
    voice_speed: Mapped[float] = mapped_column(Float, default=1.0, server_default="1.0")
    detail_level: Mapped[str] = mapped_column(String(16), default="normal", server_default="normal")
    priorities: Mapped[list[str]] = mapped_column(ARRAY(String(24)), default=list, server_default="{}")
    usual_places: Mapped[list[dict[str, Any]]] = mapped_column(JSONB, default=list, server_default="[]")
    notes: Mapped[str | None] = mapped_column(Text)
    completed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now(), onupdate=func.now()
    )


class Device(Base):
    """A phone signed in to an account. Only a SHA-256 hash of its token is stored."""

    __tablename__ = "devices"

    id: Mapped[uuid.UUID] = mapped_column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    user_id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), index=True
    )
    name: Mapped[str] = mapped_column(String(120))
    token_hash: Mapped[str] = mapped_column(String(64), unique=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    last_seen_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    revoked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class Question(Base):
    """One question and its answer, with everything needed for the results report."""

    __tablename__ = "questions"

    id: Mapped[uuid.UUID] = mapped_column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    asked_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True)
    user_id: Mapped[uuid.UUID | None] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE")
    )
    device_id: Mapped[uuid.UUID | None] = mapped_column(
        UUID(as_uuid=True), ForeignKey("devices.id", ondelete="SET NULL")
    )
    session_id: Mapped[str | None] = mapped_column(String(96))
    language: Mapped[str] = mapped_column(String(2))
    question: Mapped[str] = mapped_column(Text)
    answer: Mapped[str] = mapped_column(Text, default="")
    raw_answer: Mapped[str] = mapped_column(Text, default="")  # model output before the "safe" filter
    intent: Mapped[str] = mapped_column(String(16))
    window_from: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    window_to: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    frame_ids: Mapped[list[uuid.UUID]] = mapped_column(ARRAY(UUID(as_uuid=True)), default=list)
    confidence: Mapped[float] = mapped_column(Float)
    signals: Mapped[dict[str, Any]] = mapped_column(JSONB, default=dict)  # confidence components
    said_not_sure: Mapped[bool] = mapped_column(Boolean)
    latency_ms: Mapped[dict[str, Any]] = mapped_column(JSONB, default=dict)
    client_timing: Mapped[dict[str, Any] | None] = mapped_column(JSONB)
    model_used: Mapped[str | None] = mapped_column(String(64))
    safety_hits: Mapped[int] = mapped_column(Integer, default=0)
    error: Mapped[str | None] = mapped_column(Text)


class Alert(Base):
    """A proactive warning sent by the phone (e.g. "Door ahead")."""

    __tablename__ = "alerts"

    id: Mapped[uuid.UUID] = mapped_column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True)
    user_id: Mapped[uuid.UUID | None] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE")
    )
    kind: Mapped[str] = mapped_column(String(32))
    confidence: Mapped[float] = mapped_column(Float)
    box: Mapped[list[float] | None] = mapped_column(JSONB)
    device_id: Mapped[uuid.UUID | None] = mapped_column(
        UUID(as_uuid=True), ForeignKey("devices.id", ondelete="SET NULL")
    )


class DangerAlert(Base):
    """The blind person may be in danger: SOS, a fall, danger seen by the camera, or not moving.

    Sent by the phone; the family members linked to the person (care_links) see it on the website
    and one of them presses "I'm on it" (acknowledged). The person can cancel it ("I'm OK").
    The snapshot lives in the image store under `danger/<person>/<id>.jpg`, outside the frames'
    10-minute retention; the cleanup job removes it after 7 days and clears `snapshot_key`.
    Not the `alerts` table, which holds the phone's "Door ahead" warnings.
    """

    __tablename__ = "danger_alerts"

    id: Mapped[uuid.UUID] = mapped_column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    person_user_id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE")
    )
    device_id: Mapped[uuid.UUID | None] = mapped_column(
        UUID(as_uuid=True), ForeignKey("devices.id", ondelete="SET NULL")
    )
    kind: Mapped[str] = mapped_column(String(16))  # sos | fall | camera_danger | not_moving
    trigger: Mapped[str | None] = mapped_column(String(32))  # voice, long_press, vehicle_approaching, ...
    details: Mapped[dict[str, Any]] = mapped_column(JSONB, default=dict, server_default="{}")
    snapshot_key: Mapped[str | None] = mapped_column(Text)
    latitude: Mapped[float | None] = mapped_column(Float)
    longitude: Mapped[float | None] = mapped_column(Float)
    location_accuracy_m: Mapped[float | None] = mapped_column(REAL)
    status: Mapped[str] = mapped_column(String(16), default="open", server_default="open")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    acknowledged_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    acknowledged_by: Mapped[uuid.UUID | None] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="SET NULL")
    )
    cancelled_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class Feedback(Base):
    """User feedback form (stored only when the participant gave consent)."""

    __tablename__ = "feedback"

    id: Mapped[uuid.UUID] = mapped_column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    submitted_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    consent: Mapped[bool] = mapped_column(Boolean)
    language: Mapped[str] = mapped_column(String(2))
    alias: Mapped[str | None] = mapped_column(String(40))
    ratings: Mapped[dict[str, int]] = mapped_column(JSONB)
    would_use_again: Mapped[bool | None] = mapped_column(Boolean)
    comments: Mapped[str] = mapped_column(Text, default="")


class Heartbeat(Base):
    """Last sign of life (and small status payload) from each process, for the live status page."""

    __tablename__ = "heartbeats"

    name: Mapped[str] = mapped_column(String(64), primary_key=True)
    last_seen_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    info: Mapped[dict[str, Any]] = mapped_column(JSONB, default=dict)


# ---------------------------------------------------------------------------------------------
# Admin panel (migration 0005): remote feature switches, the cost of every paid AI call, and an
# audit log of what the team did in /admin. Owned by the admin panel (api/routes/admin.py).
# ---------------------------------------------------------------------------------------------
class FeatureFlag(Base):
    """A remote switch for one phone feature (`key`, see docs/API.md "Remote feature switches"),
    for everyone (`user_id` NULL) or one account. `enabled` false = forced off on the phone; true =
    the phone's own Settings switch decides. An account's row wins over the everyone-row."""

    __tablename__ = "feature_flags"

    id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True), primary_key=True, default=uuid.uuid4, server_default=func.gen_random_uuid()
    )
    key: Mapped[str] = mapped_column(String(48))
    user_id: Mapped[uuid.UUID | None] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), index=True
    )
    enabled: Mapped[bool] = mapped_column(Boolean)
    note: Mapped[str | None] = mapped_column(String(200))
    updated_by: Mapped[str] = mapped_column(String(64), default="admin", server_default="admin")
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())

    __table_args__ = (
        UniqueConstraint(
            "key", "user_id", name="uq_feature_flags_key_user", postgresql_nulls_not_distinct=True
        ),
    )


class AiUsage(Base):
    """One paid AI call (Claude, ElevenLabs, Gemini) and what it cost (blinder/usage.py)."""

    __tablename__ = "ai_usage"

    id: Mapped[int] = mapped_column(BigInteger, Identity(), primary_key=True)
    at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    provider: Mapped[str] = mapped_column(String(16))  # anthropic | elevenlabs | gemini
    model: Mapped[str | None] = mapped_column(String(64))
    purpose: Mapped[str] = mapped_column(String(24))  # answer, understand, verify, tts, stt, phrase...
    user_id: Mapped[uuid.UUID | None] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="SET NULL"), index=True
    )
    input_tokens: Mapped[int | None] = mapped_column(Integer)
    output_tokens: Mapped[int | None] = mapped_column(Integer)
    characters: Mapped[int | None] = mapped_column(Integer)
    audio_seconds: Mapped[float | None] = mapped_column(REAL)
    cost_usd: Mapped[Decimal] = mapped_column(Numeric(12, 6), default=Decimal(0), server_default="0")
    latency_ms: Mapped[int | None] = mapped_column(Integer)
    ok: Mapped[bool] = mapped_column(Boolean, default=True, server_default=true())

    __table_args__ = (
        CheckConstraint("provider IN ('anthropic', 'elevenlabs', 'gemini')", name="ck_ai_usage_provider"),
    )


class AdminAudit(Base):
    """What the team did in the admin panel: every write, who, to which account, with details."""

    __tablename__ = "admin_audit"

    id: Mapped[int] = mapped_column(BigInteger, Identity(), primary_key=True)
    at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    actor: Mapped[str] = mapped_column(String(64))
    action: Mapped[str] = mapped_column(String(48))
    target_user_id: Mapped[uuid.UUID | None] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="SET NULL"), index=True
    )
    target_email: Mapped[str | None] = mapped_column(String(254))
    details: Mapped[dict[str, Any]] = mapped_column(JSONB, default=dict, server_default=text("'{}'::jsonb"))


# --------------------------------------------------------------------------- end of admin panel


# ---- Family panel (migration 0005) --------------------------------------------------------------
# The family website's panel for one blind person: the phone's latest status, the location trail,
# the family's places (left / arrived alerts), the notifications those make, messages both ways and
# one Claude-written summary per day. Routes: api/routes/device.py (the phone) and
# api/routes/family_panel.py (the website); logic in blinder/familypanel/.


class DeviceStatus(Base):
    """The latest status a phone reported (one row per device, replaced on every report)."""

    __tablename__ = "device_status"

    device_id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True), ForeignKey("devices.id", ondelete="CASCADE"), primary_key=True
    )
    user_id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), index=True
    )
    battery_level: Mapped[float | None] = mapped_column(REAL)  # 0..1
    battery_state: Mapped[str | None] = mapped_column(String(16))  # unplugged | charging | full | unknown
    camera_on: Mapped[bool] = mapped_column(Boolean, default=False, server_default="false")
    streaming: Mapped[bool] = mapped_column(Boolean, default=False, server_default="false")
    thermal: Mapped[str | None] = mapped_column(String(16))  # nominal | fair | serious | critical
    network: Mapped[str | None] = mapped_column(String(16))  # wifi | cellular | wired | none
    app_version: Mapped[str | None] = mapped_column(String(32))
    reported_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    # Set when the "phone offline" notification was written; cleared (and "phone back" written)
    # when the phone reports again.
    offline_alerted_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class PersonLocation(Base):
    """One location fix from the person's phone (kept 48 hours)."""

    __tablename__ = "person_locations"

    id: Mapped[int] = mapped_column(BigInteger, Identity(), primary_key=True)
    person_user_id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE")
    )
    device_id: Mapped[uuid.UUID | None] = mapped_column(
        UUID(as_uuid=True), ForeignKey("devices.id", ondelete="SET NULL"), index=True
    )
    latitude: Mapped[float] = mapped_column(Float)
    longitude: Mapped[float] = mapped_column(Float)
    accuracy_m: Mapped[float | None] = mapped_column(REAL)
    recorded_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    received_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())


class FamilyPlace(Base):
    """A place the family marked on the map (home, work, ...), with optional left / arrived alerts.

    `is_inside` is the geofence state (None until the first clear fix), `state_changed_at` the fix
    that last changed it."""

    __tablename__ = "family_places"

    id: Mapped[uuid.UUID] = mapped_column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    person_user_id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), index=True
    )
    created_by: Mapped[uuid.UUID | None] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="SET NULL"), index=True
    )
    name: Mapped[str] = mapped_column(String(80))
    kind: Mapped[str] = mapped_column(String(16), default="other", server_default="other")
    latitude: Mapped[float] = mapped_column(Float)
    longitude: Mapped[float] = mapped_column(Float)
    radius_m: Mapped[float] = mapped_column(REAL, default=150.0, server_default="150")
    notify_leave: Mapped[bool] = mapped_column(Boolean, default=True, server_default="true")
    notify_arrive: Mapped[bool] = mapped_column(Boolean, default=True, server_default="true")
    is_inside: Mapped[bool | None] = mapped_column(Boolean)
    state_changed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())


class FamilyNotification(Base):
    """A calm notice for the family: left_place | arrived_place | phone_offline | phone_back |
    low_battery (kept 30 days). Danger alerts are their own table."""

    __tablename__ = "family_notifications"

    id: Mapped[uuid.UUID] = mapped_column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    person_user_id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE")
    )
    kind: Mapped[str] = mapped_column(String(24))
    place_id: Mapped[uuid.UUID | None] = mapped_column(
        UUID(as_uuid=True), ForeignKey("family_places.id", ondelete="SET NULL"), index=True
    )
    place_name: Mapped[str | None] = mapped_column(String(80))
    details: Mapped[dict[str, Any]] = mapped_column(JSONB, default=dict, server_default="{}")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())


class FamilyMessage(Base):
    """A message between the family and the person: `to_person` (typed on the website, spoken by
    the phone) or `from_person` (the person's voice reply). Kept 30 days."""

    __tablename__ = "family_messages"

    id: Mapped[uuid.UUID] = mapped_column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    person_user_id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE")
    )
    sender_user_id: Mapped[uuid.UUID | None] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="SET NULL"), index=True
    )
    direction: Mapped[str] = mapped_column(String(12))  # to_person | from_person
    text: Mapped[str] = mapped_column(Text)  # 1..500 characters
    language: Mapped[str | None] = mapped_column(String(8))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    delivered_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    spoken_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    read_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class DailySummary(Base):
    """One Claude-written summary of a person's day (from questions, alerts, notifications, places
    and messages, never frames), kept 30 days."""

    __tablename__ = "daily_summaries"

    person_user_id: Mapped[uuid.UUID] = mapped_column(
        UUID(as_uuid=True), ForeignKey("users.id", ondelete="CASCADE"), primary_key=True
    )
    day: Mapped[date] = mapped_column(Date, primary_key=True)
    summary: Mapped[str] = mapped_column(Text)
    stats: Mapped[dict[str, Any]] = mapped_column(JSONB, default=dict, server_default="{}")
    language: Mapped[str] = mapped_column(String(8), default="en", server_default="en")
    model: Mapped[str | None] = mapped_column(String(64))
    generated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())


# ---- end of the family panel block ---------------------------------------------------------------
