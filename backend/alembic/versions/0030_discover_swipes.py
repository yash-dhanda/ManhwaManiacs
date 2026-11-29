"""discover_swipes and discover_served: the "Discover for me" deck's own data

Revision ID: 0030_discover_swipes
Revises: 0029_drop_stale_rating_popular_rows
Create Date: 2026-11-29

A reader's verdicts on the deck's cards are owned data, not a cache, so they are
keyed like ``ai_feedback`` (``(user_id, profile_id)`` cascading from the
profile). ``discover_swipes`` holds one row per profile and title with the
genres and tags the client echoed; ``discover_served`` is the bounded log of
cards already shown. The interview's answers need no table: they ride inside
``reading_profiles.taste``.
"""

from __future__ import annotations

from collections.abc import Sequence
from typing import Union

import sqlalchemy as sa
from alembic import op

revision: str = "0030_discover_swipes"
down_revision: Union[str, Sequence[str], None] = "0029_drop_stale_rating_popular_rows"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.create_table(
        "discover_swipes",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("user_id", sa.Integer(), sa.ForeignKey("users.id"), nullable=False),
        sa.Column("profile_id", sa.Integer(), nullable=False),
        sa.Column("anilist_id", sa.Integer(), nullable=False),
        sa.Column("action", sa.String(16), nullable=False),
        sa.Column("genres", sa.Text(), nullable=False),
        sa.Column("tags", sa.Text(), nullable=False),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        sa.ForeignKeyConstraint(
            ["user_id", "profile_id"],
            ["reading_profiles.user_id", "reading_profiles.id"],
            ondelete="CASCADE",
            name="fk_discover_swipes_scope",
        ),
        sa.UniqueConstraint(
            "user_id", "profile_id", "anilist_id", name="uq_discover_swipes_target"
        ),
    )
    op.create_table(
        "discover_served",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("user_id", sa.Integer(), sa.ForeignKey("users.id"), nullable=False),
        sa.Column("profile_id", sa.Integer(), nullable=False),
        sa.Column("anilist_id", sa.Integer(), nullable=False),
        sa.ForeignKeyConstraint(
            ["user_id", "profile_id"],
            ["reading_profiles.user_id", "reading_profiles.id"],
            ondelete="CASCADE",
            name="fk_discover_served_scope",
        ),
        sa.UniqueConstraint(
            "user_id", "profile_id", "anilist_id", name="uq_discover_served_target"
        ),
    )


def downgrade() -> None:
    op.drop_table("discover_served")
    op.drop_table("discover_swipes")
