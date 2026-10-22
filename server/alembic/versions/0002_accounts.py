"""Accounts: people sign in (Sign in with Apple, or email + password) instead of pairing a phone.

- users: one row per account. `plan` is reserved for payments (added later); "free" for everyone now.
- devices: every signed-in phone now belongs to an account. Phones paired the old way
  belonged to nobody, so they are removed (signing in replaces pairing).
- frames, questions, alerts: tagged with their account, so an account only ever sees its own.
  Deleting an account deletes its rows (ON DELETE CASCADE); the account-deletion code removes
  the matching Qdrant vectors and MinIO images first.
- pairing_codes: dropped (no more QR codes).

Revision ID: 0002
Revises: 0001
Create Date: 2026-10-22
"""

from collections.abc import Sequence

import sqlalchemy as sa
from sqlalchemy.dialects import postgresql

from alembic import op

revision: str = "0002"
down_revision: str | None = "0001"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

# table -> its time column (for the "this account, newest first" index)
_TAGGED = (("frames", "captured_at"), ("questions", "asked_at"), ("alerts", "at"))


def upgrade() -> None:
    op.create_table(
        "users",
        sa.Column("id", postgresql.UUID(as_uuid=True), primary_key=True),
        sa.Column("email", sa.String(254)),  # lowercased; null for an Apple account with a hidden email
        sa.Column("password_hash", sa.String(255)),  # null = this account signs in with Apple only
        sa.Column("apple_sub", sa.String(255)),  # Apple's stable user id
        sa.Column("name", sa.String(120)),
        sa.Column("plan", sa.String(32), nullable=False, server_default="free"),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()),
        sa.Column("last_login_at", sa.DateTime(timezone=True)),
        sa.Column("disabled_at", sa.DateTime(timezone=True)),
        sa.UniqueConstraint("email", name="uq_users_email"),
        sa.UniqueConstraint("apple_sub", name="uq_users_apple_sub"),
    )

    op.execute("DELETE FROM devices")
    op.add_column(
        "devices",
        sa.Column(
            "user_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("users.id", ondelete="CASCADE"),
            nullable=False,
        ),
    )
    op.create_index("ix_devices_user_id", "devices", ["user_id"])

    for table, time_column in _TAGGED:
        # Nullable: rows from before accounts keep their history but belong to no account.
        op.add_column(
            table,
            sa.Column(
                "user_id", postgresql.UUID(as_uuid=True), sa.ForeignKey("users.id", ondelete="CASCADE")
            ),
        )
        op.create_index(f"ix_{table}_user_time", table, ["user_id", time_column])

    op.drop_table("pairing_codes")


def downgrade() -> None:
    op.create_table(
        "pairing_codes",
        sa.Column("code_hash", sa.String(64), primary_key=True),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.func.now()),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("used_at", sa.DateTime(timezone=True)),
    )
    for table, _ in _TAGGED:
        op.drop_index(f"ix_{table}_user_time", table_name=table)
        op.drop_column(table, "user_id")
    op.drop_index("ix_devices_user_id", table_name="devices")
    op.drop_column("devices", "user_id")
    op.drop_table("users")
