"""Family panel and admin panel.

Family panel: the phone's latest status (battery, camera, connection) per device, a 48-hour trail of
the person's location, the places the family draws on the map (with left / arrived alerts), the
notifications those make (left a place, arrived, phone offline, low battery), messages between the
family and the person (spoken on the phone, answered by voice), and one Claude-written summary per
person per day.

Admin panel: remote feature switches (for everyone or one account), a log of every paid AI call
(Claude, ElevenLabs, Gemini) with its cost, and an audit log of what the admin did.

Every new foreign key to users(id) is ON DELETE CASCADE (the person's own data) or SET NULL (who
did it), so deleting an account from the admin panel still works.

Retention (cleanup job): locations 48 h, notifications 30 days, messages 30 days, daily summaries
30 days, AI usage 90 days, admin audit 180 days. Device status keeps only the latest row.

Revision ID: 0005
Revises: 0004
Create Date: 2026-12-02
"""

from collections.abc import Sequence

import sqlalchemy as sa
from sqlalchemy.dialects import postgresql

from alembic import op

revision: str = "0005"
down_revision: str | None = "0004"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

_UUID = postgresql.UUID(as_uuid=True)
_TS = sa.DateTime(timezone=True)


def _users(ondelete: str) -> sa.ForeignKey:
    return sa.ForeignKey("users.id", ondelete=ondelete)


def upgrade() -> None:
    # --- Family panel -------------------------------------------------------------------------
    op.create_table(
        "device_status",
        sa.Column("device_id", _UUID, sa.ForeignKey("devices.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("user_id", _UUID, _users("CASCADE"), nullable=False),
        sa.Column("battery_level", sa.REAL, nullable=True),
        sa.Column("battery_state", sa.String(16), nullable=True),
        sa.Column("camera_on", sa.Boolean, nullable=False, server_default=sa.false()),
        sa.Column("streaming", sa.Boolean, nullable=False, server_default=sa.false()),
        sa.Column("thermal", sa.String(16), nullable=True),
        sa.Column("network", sa.String(16), nullable=True),
        sa.Column("app_version", sa.String(32), nullable=True),
        sa.Column("reported_at", _TS, nullable=False, server_default=sa.func.now()),
        sa.Column("offline_alerted_at", _TS, nullable=True),
        sa.CheckConstraint(
            "battery_level IS NULL OR (battery_level >= 0 AND battery_level <= 1)",
            name="ck_device_status_battery",
        ),
        sa.CheckConstraint(
            "battery_state IS NULL OR battery_state IN ('unplugged', 'charging', 'full', 'unknown')",
            name="ck_device_status_battery_state",
        ),
        sa.CheckConstraint(
            "network IS NULL OR network IN ('wifi', 'cellular', 'wired', 'none')",
            name="ck_device_status_network",
        ),
    )
    op.create_index("ix_device_status_user", "device_status", ["user_id"])

    op.create_table(
        "person_locations",
        sa.Column("id", sa.BigInteger, sa.Identity(), primary_key=True),
        sa.Column("person_user_id", _UUID, _users("CASCADE"), nullable=False),
        sa.Column("device_id", _UUID, sa.ForeignKey("devices.id", ondelete="SET NULL"), nullable=True),
        sa.Column("latitude", sa.Float, nullable=False),
        sa.Column("longitude", sa.Float, nullable=False),
        sa.Column("accuracy_m", sa.REAL, nullable=True),
        sa.Column("recorded_at", _TS, nullable=False),
        sa.Column("received_at", _TS, nullable=False, server_default=sa.func.now()),
        sa.CheckConstraint(
            "latitude BETWEEN -90 AND 90 AND longitude BETWEEN -180 AND 180", name="ck_person_locations_range"
        ),
    )
    op.create_index(
        "ix_person_locations_person_time", "person_locations", ["person_user_id", sa.text("recorded_at DESC")]
    )
    op.create_index("ix_person_locations_device", "person_locations", ["device_id"])

    op.create_table(
        "family_places",
        sa.Column("id", _UUID, primary_key=True, server_default=sa.text("gen_random_uuid()")),
        sa.Column("person_user_id", _UUID, _users("CASCADE"), nullable=False),
        sa.Column("created_by", _UUID, _users("SET NULL"), nullable=True),
        sa.Column("name", sa.String(80), nullable=False),
        sa.Column("kind", sa.String(16), nullable=False, server_default="other"),
        sa.Column("latitude", sa.Float, nullable=False),
        sa.Column("longitude", sa.Float, nullable=False),
        sa.Column("radius_m", sa.REAL, nullable=False, server_default="150"),
        sa.Column("notify_leave", sa.Boolean, nullable=False, server_default=sa.true()),
        sa.Column("notify_arrive", sa.Boolean, nullable=False, server_default=sa.true()),
        sa.Column("is_inside", sa.Boolean, nullable=True),
        sa.Column("state_changed_at", _TS, nullable=True),
        sa.Column("created_at", _TS, nullable=False, server_default=sa.func.now()),
        sa.CheckConstraint(
            "kind IN ('home', 'work', 'school', 'health', 'shop', 'other')", name="ck_family_places_kind"
        ),
        sa.CheckConstraint("radius_m BETWEEN 30 AND 2000", name="ck_family_places_radius"),
    )
    op.create_index("ix_family_places_person", "family_places", ["person_user_id"])
    op.create_index("ix_family_places_created_by", "family_places", ["created_by"])

    op.create_table(
        "family_notifications",
        sa.Column("id", _UUID, primary_key=True, server_default=sa.text("gen_random_uuid()")),
        sa.Column("person_user_id", _UUID, _users("CASCADE"), nullable=False),
        sa.Column("kind", sa.String(24), nullable=False),
        sa.Column("place_id", _UUID, sa.ForeignKey("family_places.id", ondelete="SET NULL"), nullable=True),
        sa.Column("place_name", sa.String(80), nullable=True),
        sa.Column("details", postgresql.JSONB, nullable=False, server_default=sa.text("'{}'::jsonb")),
        sa.Column("created_at", _TS, nullable=False, server_default=sa.func.now()),
        sa.CheckConstraint(
            "kind IN ('left_place', 'arrived_place', 'phone_offline', 'phone_back', 'low_battery')",
            name="ck_family_notifications_kind",
        ),
    )
    op.create_index(
        "ix_family_notifications_person_created",
        "family_notifications",
        ["person_user_id", sa.text("created_at DESC")],
    )
    op.create_index("ix_family_notifications_place", "family_notifications", ["place_id"])

    op.create_table(
        "family_messages",
        sa.Column("id", _UUID, primary_key=True, server_default=sa.text("gen_random_uuid()")),
        sa.Column("person_user_id", _UUID, _users("CASCADE"), nullable=False),
        sa.Column("sender_user_id", _UUID, _users("SET NULL"), nullable=True),
        sa.Column("direction", sa.String(12), nullable=False),
        sa.Column("text", sa.Text, nullable=False),
        sa.Column("language", sa.String(8), nullable=True),
        sa.Column("created_at", _TS, nullable=False, server_default=sa.func.now()),
        sa.Column("delivered_at", _TS, nullable=True),
        sa.Column("spoken_at", _TS, nullable=True),
        sa.Column("read_at", _TS, nullable=True),
        sa.CheckConstraint("direction IN ('to_person', 'from_person')", name="ck_family_messages_direction"),
        sa.CheckConstraint("char_length(text) BETWEEN 1 AND 500", name="ck_family_messages_length"),
    )
    op.create_index(
        "ix_family_messages_person_created", "family_messages", ["person_user_id", sa.text("created_at DESC")]
    )
    op.create_index("ix_family_messages_sender", "family_messages", ["sender_user_id"])

    op.create_table(
        "daily_summaries",
        sa.Column("person_user_id", _UUID, _users("CASCADE"), primary_key=True),
        sa.Column("day", sa.Date, primary_key=True),
        sa.Column("summary", sa.Text, nullable=False),
        sa.Column("stats", postgresql.JSONB, nullable=False, server_default=sa.text("'{}'::jsonb")),
        sa.Column("language", sa.String(8), nullable=False, server_default="en"),
        sa.Column("model", sa.String(64), nullable=True),
        sa.Column("generated_at", _TS, nullable=False, server_default=sa.func.now()),
    )

    # --- Admin panel --------------------------------------------------------------------------
    op.create_table(
        "feature_flags",
        sa.Column("id", _UUID, primary_key=True, server_default=sa.text("gen_random_uuid()")),
        sa.Column("key", sa.String(48), nullable=False),
        sa.Column("user_id", _UUID, _users("CASCADE"), nullable=True),
        sa.Column("enabled", sa.Boolean, nullable=False),
        sa.Column("note", sa.String(200), nullable=True),
        sa.Column("updated_by", sa.String(64), nullable=False, server_default="admin"),
        sa.Column("updated_at", _TS, nullable=False, server_default=sa.func.now()),
        sa.UniqueConstraint(
            "key", "user_id", name="uq_feature_flags_key_user", postgresql_nulls_not_distinct=True
        ),
    )
    op.create_index("ix_feature_flags_user", "feature_flags", ["user_id"])

    op.create_table(
        "ai_usage",
        sa.Column("id", sa.BigInteger, sa.Identity(), primary_key=True),
        sa.Column("at", _TS, nullable=False, server_default=sa.func.now()),
        sa.Column("provider", sa.String(16), nullable=False),
        sa.Column("model", sa.String(64), nullable=True),
        sa.Column("purpose", sa.String(24), nullable=False),
        sa.Column("user_id", _UUID, _users("SET NULL"), nullable=True),
        sa.Column("input_tokens", sa.Integer, nullable=True),
        sa.Column("output_tokens", sa.Integer, nullable=True),
        sa.Column("characters", sa.Integer, nullable=True),
        sa.Column("audio_seconds", sa.REAL, nullable=True),
        sa.Column("cost_usd", sa.Numeric(12, 6), nullable=False, server_default="0"),
        sa.Column("latency_ms", sa.Integer, nullable=True),
        sa.Column("ok", sa.Boolean, nullable=False, server_default=sa.true()),
        sa.CheckConstraint("provider IN ('anthropic', 'elevenlabs', 'gemini')", name="ck_ai_usage_provider"),
    )
    op.create_index("ix_ai_usage_at", "ai_usage", [sa.text("at DESC")])
    op.create_index("ix_ai_usage_provider_at", "ai_usage", ["provider", sa.text("at DESC")])
    op.create_index("ix_ai_usage_user", "ai_usage", ["user_id"])

    op.create_table(
        "admin_audit",
        sa.Column("id", sa.BigInteger, sa.Identity(), primary_key=True),
        sa.Column("at", _TS, nullable=False, server_default=sa.func.now()),
        sa.Column("actor", sa.String(64), nullable=False),
        sa.Column("action", sa.String(48), nullable=False),
        sa.Column("target_user_id", _UUID, _users("SET NULL"), nullable=True),
        sa.Column("target_email", sa.String(254), nullable=True),
        sa.Column("details", postgresql.JSONB, nullable=False, server_default=sa.text("'{}'::jsonb")),
    )
    op.create_index("ix_admin_audit_at", "admin_audit", [sa.text("at DESC")])
    op.create_index("ix_admin_audit_target", "admin_audit", ["target_user_id"])


def downgrade() -> None:
    for table in (
        "admin_audit",
        "ai_usage",
        "feature_flags",
        "daily_summaries",
        "family_messages",
        "family_notifications",
        "family_places",
        "person_locations",
        "device_status",
    ):
        op.drop_table(table)
