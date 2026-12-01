"""Danger alerts for the family: SOS, a fall, danger seen by the camera, or not moving for a long time.

The phone sends one when the blind person may be in danger (after asking "Are you OK?" for a fall or
not moving, and after warning them aloud for a vehicle or stairs). The family members linked to the
person (care_links) see it on the website with the snapshot and the phone's location, and one of them
presses "I'm on it". The person can cancel it ("I'm OK"). This is NOT the existing `alerts` table,
which holds the phone's "Door ahead" warnings.

Deleting the person deletes their alerts; deleting a phone or a family member keeps the alert.

Revision ID: 0004
Revises: 0003
Create Date: 2026-12-01
"""

from collections.abc import Sequence

import sqlalchemy as sa
from sqlalchemy.dialects import postgresql

from alembic import op

revision: str = "0004"
down_revision: str | None = "0003"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

_UUID = postgresql.UUID(as_uuid=True)


def upgrade() -> None:
    op.create_table(
        "danger_alerts",
        sa.Column("id", _UUID, primary_key=True, server_default=sa.text("gen_random_uuid()")),
        sa.Column("person_user_id", _UUID, sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
        sa.Column("device_id", _UUID, sa.ForeignKey("devices.id", ondelete="SET NULL"), nullable=True),
        sa.Column("kind", sa.String(16), nullable=False),
        sa.Column("trigger", sa.String(32), nullable=True),
        sa.Column("details", postgresql.JSONB, nullable=False, server_default=sa.text("'{}'::jsonb")),
        sa.Column("snapshot_key", sa.Text, nullable=True),
        sa.Column("latitude", sa.Float, nullable=True),
        sa.Column("longitude", sa.Float, nullable=True),
        sa.Column("location_accuracy_m", sa.REAL, nullable=True),
        sa.Column("status", sa.String(16), nullable=False, server_default="open"),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()),
        sa.Column("acknowledged_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("acknowledged_by", _UUID, sa.ForeignKey("users.id", ondelete="SET NULL"), nullable=True),
        sa.Column("cancelled_at", sa.DateTime(timezone=True), nullable=True),
        sa.CheckConstraint(
            "kind IN ('sos', 'fall', 'camera_danger', 'not_moving')", name="ck_danger_alerts_kind"
        ),
        sa.CheckConstraint("status IN ('open', 'acknowledged', 'cancelled')", name="ck_danger_alerts_status"),
        sa.CheckConstraint("(latitude IS NULL) = (longitude IS NULL)", name="ck_danger_alerts_latlon"),
    )
    op.create_index(
        "ix_danger_alerts_person_created", "danger_alerts", ["person_user_id", sa.text("created_at DESC")]
    )
    op.create_index("ix_danger_alerts_device", "danger_alerts", ["device_id"])
    op.create_index("ix_danger_alerts_ack_by", "danger_alerts", ["acknowledged_by"])


def downgrade() -> None:
    op.drop_index("ix_danger_alerts_ack_by", table_name="danger_alerts")
    op.drop_index("ix_danger_alerts_device", table_name="danger_alerts")
    op.drop_index("ix_danger_alerts_person_created", table_name="danger_alerts")
    op.drop_table("danger_alerts")
