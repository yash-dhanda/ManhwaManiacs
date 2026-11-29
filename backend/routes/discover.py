"""Discover: the genre grid (``GET /discover/genre/{genre}/ai``) and "Discover
for me" -- the interview, the endless deck and its swipes."""

from __future__ import annotations

from typing import Annotated, Any, Literal

from fastapi import APIRouter, Depends, Path, Query, Request, Response
from pydantic import BaseModel, ConfigDict, Field

from core.profile_context import require_profile_context
from core.rate_limit import limiter, sources_limit
from services.discover_service import (
    FEED_LIMIT_DEFAULT,
    FEED_LIMIT_MAX,
    DiscoverService,
    get_discover_service,
)
from services.suggestion_service import SuggestionService, get_suggestion_service
from services.world_recs import WorldRecs, get_world_recs

router = APIRouter(prefix="/discover", tags=["discover"])


@router.get("/genre/{genre}/ai")
@limiter.limit(sources_limit)
def genre_ai(
    request: Request,
    response: Response,  # slowapi injects X-RateLimit-* headers into this
    service: Annotated[SuggestionService, Depends(get_suggestion_service)],
    world: Annotated[WorldRecs, Depends(get_world_recs)],
    genre: Annotated[str, Path(min_length=1, max_length=64)],
    cursor: Annotated[int, Query(ge=0, le=1000)] = 0,
) -> dict[str, object]:
    """One page of manhwa in ``genre``: DeepSeek names ~40 not on earlier pages,
    AniList confirms each (invented titles are dropped, counted in
    ``dropped``), cards are WorldItems. ``next_cursor`` is null only when the
    AI is unavailable AND the catalogue's own listing has run out.
    Rate-limited on the sources bucket: a cold page is ~40 AniList lookups."""
    return service.genre_page(genre, cursor, world=world)


# --- Discover for me ---------------------------------------------------------------------
#
# Every route below is the active profile's own (the deck, the answers and the
# verdicts are per profile), so each needs one; none is shared between profiles.

DiscoverDep = Annotated[DiscoverService, Depends(get_discover_service)]
_profile = [Depends(require_profile_context)]


class InterviewBody(BaseModel):
    """``answers`` merge into the stored ones (``null`` clears one); ``skipped``
    ids are added to the skipped set. Values are checked per question."""

    model_config = ConfigDict(extra="forbid")

    answers: dict[Annotated[str, Field(max_length=40)], Any] = Field(
        default_factory=dict, max_length=40
    )
    skipped: list[Annotated[str, Field(max_length=40)]] = Field(
        default_factory=list, max_length=40
    )


class SwipeBody(BaseModel):
    model_config = ConfigDict(extra="forbid")

    anilist_id: int = Field(ge=1, le=2**31 - 1)
    action: Literal["not_interested", "start_reading", "already_read"]
    genres: list[Annotated[str, Field(min_length=1, max_length=40)]] = Field(
        default_factory=list, max_length=12
    )
    tags: list[Annotated[str, Field(min_length=1, max_length=40)]] = Field(
        default_factory=list, max_length=12
    )


@router.get("/interview", dependencies=_profile)
def get_interview(service: DiscoverDep) -> dict[str, object]:
    """Every question, the answers so far, what was skipped and what to ask next."""
    return service.interview()


@router.put("/interview", dependencies=_profile)
@limiter.limit(sources_limit)
def put_interview(
    request: Request,
    response: Response,  # slowapi injects X-RateLimit-* headers into this
    body: InterviewBody,
    service: DiscoverDep,
) -> dict[str, object]:
    """Answer, clear or skip questions. A bad question id, option or value is
    422 ``taste_invalid`` and nothing is stored. Title answers are looked up on
    AniList (cached), hence the sources bucket."""
    return service.put_interview(body.answers, body.skipped)


@router.get("/interview/next", dependencies=_profile)
def get_interview_next(service: DiscoverDep) -> dict[str, object]:
    return service.next()


@router.get("/feed", dependencies=_profile)
@limiter.limit(sources_limit)
def get_feed(
    request: Request,
    response: Response,  # slowapi injects X-RateLimit-* headers into this
    service: DiscoverDep,
    cursor: str | None = None,
    limit: Annotated[int, Query(ge=1, le=FEED_LIMIT_MAX)] = FEED_LIMIT_DEFAULT,
) -> dict[str, object]:
    """The next page of the deck: cards the owner has not seen, swiped or
    refused, shaped by the interview and the swipes. ``cursor`` is opaque (one
    that is not ours, however long, starts the deck over). A cold page makes up
    to a dozen public-API calls, hence the sources bucket."""
    return service.feed(cursor, limit)


@router.post("/swipe", dependencies=_profile)
def post_swipe(body: SwipeBody, service: DiscoverDep) -> dict[str, object]:
    return service.swipe(body.anilist_id, body.action, body.genres, body.tags)


@router.delete("/swipe/{anilist_id}", dependencies=_profile)
def delete_swipe(
    anilist_id: Annotated[int, Path(ge=1, le=2**31 - 1)], service: DiscoverDep
) -> dict[str, object]:
    return service.undo(anilist_id)
