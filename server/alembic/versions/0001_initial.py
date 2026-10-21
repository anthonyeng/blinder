"""Initial schema: frames, questions, devices, pairing codes, alerts, feedback, heartbeats.

Also creates the multilingual full-text search configuration `blinder_multi`
(the `simple` parser + `unaccent`, so "Pharmacie", "pharmacie" and "pharmacié"
all match, and Arabic words are indexed as-is) and enables pg_trgm for fuzzy
matching of OCR text.

Revision ID: 0001
Revises:
Create Date: 2026-10-21
"""

from collections.abc import Sequence

import sqlalchemy as sa
from sqlalchemy.dialects import postgresql

from alembic import op

revision: str = "0001"
down_revision: str | None = None
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.execute("CREATE EXTENSION IF NOT EXISTS unaccent")
    op.execute("CREATE EXTENSION IF NOT EXISTS pg_trgm")
    op.execute(
        """
        DO $$
        BEGIN
          IF NOT EXISTS (SELECT 1 FROM pg_ts_config WHERE cfgname = 'blinder_multi') THEN
            CREATE TEXT SEARCH CONFIGURATION blinder_multi (COPY = simple);
            ALTER TEXT SEARCH CONFIGURATION blinder_multi
              ALTER MAPPING FOR hword, hword_part, word WITH unaccent, simple;
          END IF;
        END $$;
        """
    )

    op.create_table(
        "frames",
        sa.Column("id", postgresql.UUID(as_uuid=True), primary_key=True),
        sa.Column("session_id", sa.String(96), nullable=False),
        sa.Column("captured_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("image_key", sa.String(256), nullable=False),
        sa.Column("width", sa.Integer, nullable=False),
        sa.Column("height", sa.Integer, nullable=False),
        sa.Column("ocr_text", sa.Text, nullable=False, server_default=""),
        sa.Column("ocr_confidence", sa.Float),
        sa.Column("ocr_lines", postgresql.JSONB, nullable=False, server_default="[]"),
        sa.Column(
            "ocr_tsv",
            postgresql.TSVECTOR,
            sa.Computed("to_tsvector('blinder_multi'::regconfig, coalesce(ocr_text, ''))", persisted=True),
        ),
        sa.Column("objects", postgresql.JSONB, nullable=False, server_default="[]"),
        sa.Column("sharpness", sa.Float, nullable=False),
        sa.Column("brightness", sa.Float, nullable=False),
        sa.Column("novelty", sa.Float, nullable=False),
        sa.Column("informativeness", sa.Float, nullable=False, server_default="0"),
        sa.Column("enhanced", sa.Boolean, nullable=False, server_default="false"),
        sa.Column("faces_blurred", sa.Integer, nullable=False, server_default="0"),
        sa.Column("phone_scores", postgresql.JSONB),
        sa.Column("ocr_done", sa.Boolean, nullable=False, server_default="false"),
        sa.Column("objects_done", sa.Boolean, nullable=False, server_default="false"),
        sa.Column("embed_done", sa.Boolean, nullable=False, server_default="false"),
        sa.Column("ready_at", sa.DateTime(timezone=True)),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()),
    )
    op.create_index("ix_frames_captured_at", "frames", ["captured_at"])
    op.create_index("ix_frames_session_id", "frames", ["session_id"])
    op.create_index("ix_frames_ocr_tsv", "frames", ["ocr_tsv"], postgresql_using="gin")
    op.create_index(
        "ix_frames_ocr_text_trgm",
        "frames",
        ["ocr_text"],
        postgresql_using="gin",
        postgresql_ops={"ocr_text": "gin_trgm_ops"},
    )

    op.create_table(
        "devices",
        sa.Column("id", postgresql.UUID(as_uuid=True), primary_key=True),
        sa.Column("name", sa.String(120), nullable=False),
        sa.Column("token_hash", sa.String(64), nullable=False, unique=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()),
        sa.Column("last_seen_at", sa.DateTime(timezone=True)),
        sa.Column("revoked_at", sa.DateTime(timezone=True)),
    )

    op.create_table(
        "pairing_codes",
        sa.Column("code_hash", sa.String(64), primary_key=True),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("used_at", sa.DateTime(timezone=True)),
    )

    op.create_table(
        "questions",
        sa.Column("id", postgresql.UUID(as_uuid=True), primary_key=True),
        sa.Column("asked_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column(
            "device_id", postgresql.UUID(as_uuid=True), sa.ForeignKey("devices.id", ondelete="SET NULL")
        ),
        sa.Column("session_id", sa.String(96)),
        sa.Column("language", sa.String(2), nullable=False),
        sa.Column("question", sa.Text, nullable=False),
        sa.Column("answer", sa.Text, nullable=False, server_default=""),
        sa.Column("raw_answer", sa.Text, nullable=False, server_default=""),
        sa.Column("intent", sa.String(16), nullable=False),
        sa.Column("window_from", sa.DateTime(timezone=True)),
        sa.Column("window_to", sa.DateTime(timezone=True)),
        sa.Column(
            "frame_ids", postgresql.ARRAY(postgresql.UUID(as_uuid=True)), nullable=False, server_default="{}"
        ),
        sa.Column("confidence", sa.Float, nullable=False),
        sa.Column("signals", postgresql.JSONB, nullable=False, server_default="{}"),
        sa.Column("said_not_sure", sa.Boolean, nullable=False),
        sa.Column("latency_ms", postgresql.JSONB, nullable=False, server_default="{}"),
        sa.Column("client_timing", postgresql.JSONB),
        sa.Column("model_used", sa.String(64)),
        sa.Column("safety_hits", sa.Integer, nullable=False, server_default="0"),
        sa.Column("error", sa.Text),
    )
    op.create_index("ix_questions_asked_at", "questions", ["asked_at"])

    op.create_table(
        "alerts",
        sa.Column("id", postgresql.UUID(as_uuid=True), primary_key=True),
        sa.Column("at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("kind", sa.String(32), nullable=False),
        sa.Column("confidence", sa.Float, nullable=False),
        sa.Column("box", postgresql.JSONB),
        sa.Column(
            "device_id", postgresql.UUID(as_uuid=True), sa.ForeignKey("devices.id", ondelete="SET NULL")
        ),
    )
    op.create_index("ix_alerts_at", "alerts", ["at"])

    op.create_table(
        "feedback",
        sa.Column("id", postgresql.UUID(as_uuid=True), primary_key=True),
        sa.Column("submitted_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()),
        sa.Column("consent", sa.Boolean, nullable=False),
        sa.Column("language", sa.String(2), nullable=False),
        sa.Column("alias", sa.String(40)),
        sa.Column("ratings", postgresql.JSONB, nullable=False),
        sa.Column("would_use_again", sa.Boolean),
        sa.Column("comments", sa.Text, nullable=False, server_default=""),
        sa.CheckConstraint("consent", name="feedback_requires_consent"),
    )

    op.create_table(
        "heartbeats",
        sa.Column("name", sa.String(64), primary_key=True),
        sa.Column("last_seen_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("info", postgresql.JSONB, nullable=False, server_default="{}"),
    )


def downgrade() -> None:
    for table in ("heartbeats", "feedback", "alerts", "questions", "pairing_codes", "devices", "frames"):
        op.drop_table(table)
    op.execute("DROP TEXT SEARCH CONFIGURATION IF EXISTS blinder_multi")
