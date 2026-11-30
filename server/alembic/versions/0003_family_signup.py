"""Family sign-up: a family member registers on the website, pays (demo checkout), and sets up the
blind person they help with a short survey.

- users.role: "person" (the blind user, signs in on the iPhone) or "family" (signs in on the website).
  Every existing account is a person.
- care_links: which family members look after which person (many to many).
- subscriptions: one per person; the family member who pays is the payer. The demo checkout never
  charges and keeps only the card brand and last four digits (`demo` = true).
- person_profiles: the setup survey, one row per person; Sighter reads it to personalise answers.

Every foreign key cascades (or sets null for the payer), so deleting an account still removes
everything that belongs to it.

Revision ID: 0003
Revises: 0002
Create Date: 2026-11-30
"""

from collections.abc import Sequence

import sqlalchemy as sa
from sqlalchemy.dialects import postgresql

from alembic import op

revision: str = "0003"
down_revision: str | None = "0002"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

_UUID = postgresql.UUID(as_uuid=True)
_NOW = sa.func.now()


def upgrade() -> None:
    op.add_column("users", sa.Column("role", sa.String(16), nullable=False, server_default="person"))
    op.create_check_constraint("ck_users_role", "users", "role IN ('person', 'family')")

    op.create_table(
        "care_links",
        sa.Column("family_user_id", _UUID, sa.ForeignKey("users.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("person_user_id", _UUID, sa.ForeignKey("users.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("relationship", sa.String(32)),  # daughter, son, partner, parent, friend, caregiver, other
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False, server_default=_NOW),
    )
    op.create_index("ix_care_links_person", "care_links", ["person_user_id"])

    op.create_table(
        "subscriptions",
        sa.Column("id", _UUID, primary_key=True, server_default=sa.text("gen_random_uuid()")),
        sa.Column(
            "person_user_id",
            _UUID,
            sa.ForeignKey("users.id", ondelete="CASCADE"),
            nullable=False,
            unique=True,
        ),
        sa.Column("payer_user_id", _UUID, sa.ForeignKey("users.id", ondelete="SET NULL")),
        sa.Column("plan", sa.String(32), nullable=False, server_default="sighter_plus"),
        sa.Column("status", sa.String(16), nullable=False),
        sa.Column("price_cents", sa.Integer, nullable=False, server_default="999"),
        sa.Column("currency", sa.String(3), nullable=False, server_default="usd"),
        sa.Column("trial_ends_at", sa.DateTime(timezone=True)),
        sa.Column("current_period_end", sa.DateTime(timezone=True)),
        sa.Column("card_brand", sa.String(16)),
        sa.Column("card_last4", sa.String(4)),
        sa.Column("demo", sa.Boolean, nullable=False, server_default=sa.true()),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False, server_default=_NOW),
        sa.Column("canceled_at", sa.DateTime(timezone=True)),
        sa.CheckConstraint(
            "status IN ('trialing', 'active', 'past_due', 'canceled')", name="ck_subscriptions_status"
        ),
    )
    op.create_index("ix_subscriptions_payer", "subscriptions", ["payer_user_id"])

    op.create_table(
        "person_profiles",
        sa.Column("person_user_id", _UUID, sa.ForeignKey("users.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("preferred_name", sa.String(80)),
        sa.Column("vision", sa.String(16)),  # no_light | light_only | low_vision
        sa.Column("mobility_aid", sa.String(16)),  # white_cane | guide_dog | both | none
        sa.Column("languages", postgresql.ARRAY(sa.String(8)), nullable=False, server_default="{en}"),
        sa.Column("voice_speed", sa.Float, nullable=False, server_default="1.0"),
        sa.Column(
            "detail_level", sa.String(16), nullable=False, server_default="normal"
        ),  # short | normal | detailed
        sa.Column("priorities", postgresql.ARRAY(sa.String(24)), nullable=False, server_default="{}"),
        sa.Column("usual_places", postgresql.JSONB, nullable=False, server_default=sa.text("'[]'::jsonb")),
        sa.Column("notes", sa.Text),
        sa.Column("completed_at", sa.DateTime(timezone=True)),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False, server_default=_NOW),
        sa.CheckConstraint("voice_speed BETWEEN 0.5 AND 2.0", name="ck_person_profiles_voice_speed"),
    )


def downgrade() -> None:
    op.drop_table("person_profiles")
    op.drop_index("ix_subscriptions_payer", table_name="subscriptions")
    op.drop_table("subscriptions")
    op.drop_index("ix_care_links_person", table_name="care_links")
    op.drop_table("care_links")
    op.drop_constraint("ck_users_role", "users", type_="check")
    op.drop_column("users", "role")
