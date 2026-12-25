"""The "Discover for me" deck's engine: what may be shown, how it is ranked,
where candidates come from, and how a page picks up where the last one ended.

Free first. Every candidate comes from the worldwide catalogue the app already
reads (AniList, through ``WorldCatalog`` and its table cache); nothing here
asks a source connector anything and nothing here is paid for. The model, when
there is one, only re-orders a page afterwards (``discover_service``).

Candidates arrive on three kinds of lane:

* **recs** -- AniList's "readers also liked" for the owner's seeds (favourites,
  swipes they said yes to, the series they are deepest into), walked
  breadth-first: the recommendations of a recommendation become seeds
  themselves, so the walk has no end short of the catalogue's.
* **fit lanes** -- paged AniList listings for the genres and tags the owner
  loves, in the formats and countries they chose, plus the plain trending list
  of those formats.
* **explore lanes** -- the same listings for genres the owner has NOT said
  anything about, which keep off-profile candidates coming. A card is
  off-profile by what it is (``matches_profile``), not by the lane it was
  found on, and the exploration share of a page is drawn from those.

State is a handful of numbers: each lane's page, the seeds still to expand,
the seeds already expanded (:class:`DeckState`, carried in the opaque cursor).
A lane advances only when its current page has nothing left to offer, and what
has been shown, swiped or refused is remembered server-side, so nothing is
lost between pages and nothing repeats. A page of cold AniList reads is
bounded (``FETCH_BUDGET``): AniList allows about 90 requests a minute, and one
swipe session must never be a scrape storm.
"""

from __future__ import annotations

import base64
import hashlib
import json
import logging
import math
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Any

from core.content_rating import has_prohibited_tag
from services.discover_interview import (
    GEM_POPULARITY_MAX,
    FeedSpec,
)
from services.world_recs import ANILIST_GENRES, WorldCatalog, media_tags

logger = logging.getLogger(__name__)

#: AniList network answers one request may ask for. A page that finds nothing
#: with these is given ``FETCH_BUDGET_EMPTY`` before it answers empty.
FETCH_BUDGET = 6
FETCH_BUDGET_EMPTY = 12
#: Lane pages / seed expansions one request may LOOK at, cached or not.
MAX_STEPS = 60
#: A lane this deep is finished (AniList itself stops paging well before it).
MAX_LANE_PAGE = 100
FRONTIER_MAX = 40
EXPANDED_MAX = 120
#: Work units per request and kind (a unit is one seed or one lane page).
RECS_PER_REQUEST = 2
FIT_PER_REQUEST = 3
#: Fit-lane facets (genres + tags) a spec may spawn lanes for.
MAX_FACETS = 8
EXPLORE_FACETS = 6
#: Cursor guards.
MAX_CURSOR_CHARS = 4096
MAX_PAGES_SERVED = 100_000

#: Genres offered to the explore lanes, in the order they are tried.
EXPLORE_ORDER = (
    "Fantasy", "Drama", "Comedy", "Mystery", "Sci-Fi", "Adventure", "Slice of Life",
    "Psychological", "Supernatural", "Romance", "Thriller", "Action", "Horror", "Sports",
    "Mecha", "Music", "Mahou Shoujo", "Ecchi",
)

# --- what may be shown at all --------------------------------------------------------


def _lower(names: Any) -> set[str]:
    return {str(n).casefold() for n in names or []}


def hard_filter(media: dict[str, Any], spec: FeedSpec, year: int) -> bool:
    """Whether ``media`` passes every hard rule the spec holds (and the two
    that hold whatever the spec says: nothing unreleased, nothing carrying a
    prohibited tag). Pure; the per-profile exclusions are ``Gate``'s."""
    media_id = media.get("id")
    if not isinstance(media_id, int) or isinstance(media_id, bool) or media_id < 1:
        return False
    country, fmt = media.get("countryOfOrigin"), media.get("format")
    if spec.scopes and not any(s.matches(country, fmt) for s in spec.scopes):
        return False
    status = media.get("status")
    if status == "NOT_YET_RELEASED":
        return False
    if spec.status_allowed is not None and status not in spec.status_allowed:
        return False
    if isinstance(status, str) and status.casefold() in spec.avoid_statuses:
        return False
    chapters = media.get("chapters")
    if isinstance(chapters, int) and chapters > 0:
        if spec.chapters_min is not None and chapters < spec.chapters_min:
            return False
        if spec.chapters_max is not None and chapters > spec.chapters_max:
            return False
    started = (media.get("startDate") or {}).get("year")
    if spec.year_min is not None and not (isinstance(started, int) and started >= spec.year_min):
        return False
    if spec.year_max is not None and not (isinstance(started, int) and started <= spec.year_max):
        return False
    if spec.min_score:
        average = media.get("averageScore")
        if not isinstance(average, (int, float)) or average < spec.min_score:
            return False
    genres_raw = list(media.get("genres") or [])
    tags_raw = media_tags(media)
    genres, tags = _lower(genres_raw), _lower(tags_raw)
    if genres & spec.avoid or genres & spec.avoid_genres_hard or tags & spec.avoid_tags:
        return False
    # Not a preference and not the 18+ gate: unconditional, as in
    # ``core.content_rating``.
    if has_prohibited_tag(genres_raw + tags_raw):
        return False
    if (media.get("isAdult") or "hentai" in genres) and not spec.adult_allowed:
        return False
    if spec.popularity == "gems":
        popularity = media.get("popularity")
        if isinstance(popularity, int) and popularity > GEM_POPULARITY_MAX:
            return False
    return True


class Gate:
    """What this profile's deck may offer: the spec's hard filters plus the
    per-profile exclusions (swiped, refused, served, followed or read,
    carried by a source already refused)."""

    def __init__(
        self,
        spec: FeedSpec,
        *,
        year: int,
        hidden: Callable[[dict[str, Any]], bool],
        refused_ids: set[int],
        excluded_ids: set[int],
        title_excluded: Callable[[dict[str, Any]], bool],
        availability: Callable[[dict[str, Any]], list[dict[str, str]]],
        refused_pairs: set[tuple[str, str]],
    ) -> None:
        self.spec = spec
        self._year = year
        self._hidden = hidden
        self._refused_ids = refused_ids
        self._excluded_ids = excluded_ids
        self._title_excluded = title_excluded
        self._availability = availability
        self._refused_pairs = refused_pairs

    def seedable(self, media: dict[str, Any]) -> bool:
        """May this series seed more recommendations? Anything the deck could
        show, whether or not it already has -- a card already served is
        exactly how the walk got here -- but never a refused one."""
        return (
            hard_filter(media, self.spec, self._year)
            and not self._hidden(media)
            and media["id"] not in self._refused_ids
        )

    def eligible(self, media: dict[str, Any]) -> bool:
        if not self.seedable(media) or media["id"] in self._excluded_ids:
            return False
        if self._title_excluded(media):
            return False
        if self.spec.available_only or self._refused_pairs:
            available = self._availability(media)
            if self.spec.available_only and not available:
                return False
            if any((a["source_id"], a["series_key"]) in self._refused_pairs for a in available):
                return False
        return True


# --- ranking ---------------------------------------------------------------------------


def _tag_weights(media: dict[str, Any]) -> dict[str, float]:
    """Casefolded tag -> how much of the series it is (0.5 to 1)."""
    return {
        str(t["name"]).casefold(): 0.5 + 0.5 * min(100, max(0, t.get("rank") or 0)) / 100
        for t in media.get("tags") or []
        if isinstance(t, dict) and t.get("name")
    }


def _clamp(value: float, bound: float) -> float:
    return max(-bound, min(bound, value))


def quality(media: dict[str, Any], spec: FeedSpec) -> float:
    """Rating and popularity as the popularity answer wants them weighed."""
    average = media.get("averageScore")
    rating = (average / 100) if isinstance(average, (int, float)) else 0.5
    popularity = media.get("popularity")
    reach = min(1.0, math.log10(max(popularity, 1)) / 5) if isinstance(popularity, int) else 0.5
    if spec.popularity == "gems":
        return 0.7 * rating + 0.4 * (1.0 - reach)
    if spec.popularity == "known":
        return 0.4 * rating + 0.4 * reach
    return 0.5 * rating + 0.1 * reach


#: A learned affinity this strong counts as "on the owner's profile" too.
LEARNED_MATCH = 0.3


def matches_profile(media: dict[str, Any], spec: FeedSpec) -> bool:
    """Whether ``media`` has anything to do with what the owner asked for or
    has shown they like: a loved or liked genre, a theme, setting, mood or
    protagonist tag, or a genre or tag the swipes lean towards. What does not
    is "off-profile": the pool the exploration share is drawn from, whichever
    lane it came from."""
    genres = {str(g).casefold() for g in media.get("genres") or []}
    tags = set(_tag_weights(media))
    return bool(
        genres & (spec.loved | spec.liked | spec.setting_genres | spec.mood_genres)
        or tags & (spec.theme_tags | spec.setting_tags | spec.protagonist_tags | spec.mood_tags)
        or any(spec.genre_aff.get(g, 0.0) >= LEARNED_MATCH for g in genres)
        or any(spec.tag_aff.get(t, 0.0) >= LEARNED_MATCH for t in tags)
    )


def score(media: dict[str, Any], spec: FeedSpec, *, rec: float = 0.0, explore: bool = False) -> float:
    """How well ``media`` suits the owner (higher is better). ``rec`` is how
    strongly readers recommended it for a seed, 0 to 1.

    ``explore`` ranks an off-profile card: its quality, and a refusal the
    swipes taught, but none of the interview's wishes (it matches none of
    them anyway) -- that slot exists to show something they did not ask for."""
    genres = [str(g).casefold() for g in media.get("genres") or []]
    tags = _tag_weights(media)
    genre_aff = _clamp(sum(spec.genre_aff.get(g, 0.0) for g in genres), 2.0)
    tag_aff = _clamp(sum(spec.tag_aff.get(t, 0.0) * w for t, w in tags.items()), 2.0)
    total = quality(media, spec)
    if explore:
        return total + 0.5 * min(0.0, genre_aff) + 0.5 * min(0.0, tag_aff)
    total += 0.6 * genre_aff + 0.5 * tag_aff + 0.35 * rec
    total += sum(1.0 if g in spec.loved else 0.5 if g in spec.liked else 0.0 for g in genres)
    total += min(3, sum(1 for t in tags if t in spec.theme_tags)) * 0.9
    total += min(2, sum(1 for t in tags if t in spec.setting_tags)) * 0.5
    total += 0.4 * min(2, sum(1 for g in genres if g in spec.setting_genres))
    total += 0.7 * min(1, sum(1 for t in tags if t in spec.protagonist_tags))
    total += 0.4 * min(2, sum(1 for g in genres if g in spec.mood_genres))
    total += 0.4 * min(2, sum(1 for t in tags if t in spec.mood_tags))
    total += 0.35 * sum(w for g, w in spec.pacing_genres if g in genres)
    total += 0.35 * sum(w for t, w in spec.pacing_tags if t in tags)
    if spec.style_countries and media.get("countryOfOrigin") in {c.upper() for c in spec.style_countries}:
        total += 0.3
    total += 0.2 * min(2, sum(1 for g in genres if g in spec.style_genres))
    total += 0.2 * min(2, sum(1 for t in tags if t in spec.style_tags))
    started = (media.get("startDate") or {}).get("year")
    if spec.style_old and isinstance(started, int) and started <= 2008:
        total += 0.3
    for level, present in (
        (spec.romance_level, "romance" in genres or "love triangle" in tags),
        (spec.action_level, "action" in genres or "martial arts" in tags),
    ):
        if level is not None and present:
            total += 0.8 * (level - 3) / 2
    if spec.violence_level is not None and spec.violence_level >= 4:
        if any(t in tags for t in ("gore", "violence")):
            total += 0.4
    return total


# --- lanes ---------------------------------------------------------------------------------


@dataclass(frozen=True)
class Lane:
    key: str
    role: str  # fit | trend | explore
    args: dict[str, Any] = field(compare=False)


def _lane(role: str, args: dict[str, Any]) -> Lane:
    digest = hashlib.sha1(json.dumps(args, sort_keys=True).encode()).hexdigest()[:8]
    return Lane(digest, role, args)


def build_lanes(spec: FeedSpec) -> tuple[list[Lane], list[Lane], list[Lane]]:
    """``(fit, trend, explore)`` lanes for a spec. Lane keys name the whole
    query, so a changed answer yields new lanes (starting at page one) instead
    of resuming a page of the old question."""
    gems = spec.popularity == "gems"
    filters = spec.server_filters()
    fit_sort = "SCORE_DESC" if gems else "POPULARITY_DESC"
    trend_sort = "SCORE_DESC" if gems else "TRENDING_DESC"

    def base(scope) -> dict[str, Any]:
        return {"country": scope.country, "formats": list(scope.formats), **filters}

    facets: list[tuple[str, str]] = []
    facets += [("tag", t) for t in spec.tag_lanes]
    facets += [("genre", g) for g in spec.loved_order]
    facets += [("genre", g) for g in spec.liked_order]
    facets += [("genre", g) for g in spec.genre_lanes_extra]
    seen: set[tuple[str, str]] = set()
    unique = [f for f in facets if not (f in seen or seen.add(f))]
    # Country-major, so a page that visits only the first few lanes still
    # meets every facet in the first country before it meets the second.
    fit = [
        _lane("fit", {**base(scope), "sort": fit_sort, kind: value})
        for scope in spec.scopes
        for kind, value in unique[:MAX_FACETS]
    ]
    trend = [_lane("trend", {**base(scope), "sort": trend_sort}) for scope in spec.scopes]
    known = spec.loved | spec.liked | spec.avoid | spec.avoid_genres_hard
    off = [g for g in EXPLORE_ORDER if g in ANILIST_GENRES and g.casefold() not in known]
    explore = [
        _lane("explore", {**base(scope), "sort": fit_sort, "genre": genre})
        for genre in off[:EXPLORE_FACETS]
        for scope in spec.scopes
    ]
    return fit, trend, explore


# --- the cursor ----------------------------------------------------------------------------


@dataclass
class DeckState:
    """Where the walk stands. ``n`` pages served, each lane's page (-1 once the
    lane has ended), the seeds still to expand and those already expanded."""

    n: int = 0
    lanes: dict[str, int] = field(default_factory=dict)
    frontier: list[int] = field(default_factory=list)
    expanded: list[int] = field(default_factory=list)

    def encode(self) -> str:
        payload = {
            "v": 1,
            "n": self.n,
            "l": self.lanes,
            "f": self.frontier[:FRONTIER_MAX],
            "x": self.expanded[-EXPANDED_MAX:],
        }
        raw = json.dumps(payload, separators=(",", ":")).encode()
        return base64.urlsafe_b64encode(raw).decode().rstrip("=")

    @classmethod
    def decode(cls, cursor: str | None, lane_keys: set[str]) -> "DeckState | None":
        """The state ``cursor`` carries, or ``None`` for anything that is not
        one this server wrote: wrong shape, out-of-range number, oversize,
        garbage. The caller starts the deck over; it never raises. Lane keys
        that name no current lane are dropped (the answers changed)."""
        if not cursor or len(cursor) > MAX_CURSOR_CHARS:
            return None
        try:
            raw = base64.urlsafe_b64decode(cursor + "=" * (-len(cursor) % 4))
            data = json.loads(raw.decode("utf-8"))
            if not isinstance(data, dict) or data.get("v") != 1:
                return None
            n, lanes, frontier, expanded = data["n"], data["l"], data["f"], data["x"]
            if not (_int(n) and 0 <= n <= MAX_PAGES_SERVED):
                return None
            if not isinstance(lanes, dict) or len(lanes) > 200:
                return None
            if not all(
                isinstance(k, str) and len(k) <= 16 and _int(v) and -1 <= v <= MAX_LANE_PAGE
                for k, v in lanes.items()
            ):
                return None
            for ids, cap in ((frontier, FRONTIER_MAX), (expanded, EXPANDED_MAX)):
                if not isinstance(ids, list) or len(ids) > cap:
                    return None
                if not all(_int(i) and 1 <= i <= 2**31 - 1 for i in ids):
                    return None
        except (ValueError, KeyError, TypeError, UnicodeDecodeError, RecursionError):
            return None
        return cls(
            n=n,
            lanes={k: v for k, v in lanes.items() if k in lane_keys},
            frontier=list(dict.fromkeys(frontier)),
            expanded=list(dict.fromkeys(expanded)),
        )


def _int(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


# --- the walk ----------------------------------------------------------------------------


@dataclass
class Cand:
    media: dict[str, Any]
    origin: str  # recs | fit | trend | explore
    rec: float = 0.0

    @property
    def id(self) -> int:
        return int(self.media["id"])


@dataclass
class Walk:
    pool: dict[int, Cand]
    state: DeckState
    failed: bool
    #: True when nothing is left to walk: every lane has ended and no seed has
    #: anything left to recommend.
    exhausted: bool


class Walker:
    """Fills a pool of eligible candidates for one page, within a budget of
    cold catalogue reads, and advances the :class:`DeckState`."""

    def __init__(
        self,
        catalog: WorldCatalog,
        spec: FeedSpec,
        gate: Gate,
        state: DeckState,
        *,
        limit: int,
    ) -> None:
        self.catalog = catalog
        self.spec = spec
        self.gate = gate
        self.state = state
        self.limit = limit
        self.pool: dict[int, Cand] = {}
        self.steps = 0
        self.failed = False
        #: Seeds this request has already read (a seed with cards left stays in
        #: the frontier, and must not be read twice in one request).
        self._seen_seeds: set[int] = set()
        self._start = catalog.fetches
        self.fit, self.trend, self.explore = build_lanes(spec)
        for seed in reversed(spec.seed_ids):
            if seed not in state.frontier and seed not in state.expanded:
                state.frontier.insert(0, seed)
        del state.frontier[FRONTIER_MAX:]

    # budget ---------------------------------------------------------------

    def _budget(self) -> int:
        return FETCH_BUDGET if self.pool else FETCH_BUDGET_EMPTY

    def _sync(self) -> bool:
        """Cache-only once the budget is spent or the catalog has failed."""
        spent = self.catalog.fetches - self._start
        if self.catalog.failed:
            self.failed = True
        self.catalog.offline = self.failed or spent >= self._budget()
        return not self.catalog.offline

    # units ----------------------------------------------------------------

    def _add(self, media: dict[str, Any], origin: str, rec: float = 0.0) -> None:
        self.pool.setdefault(int(media["id"]), Cand(media, origin, rec))

    def _recs(self) -> bool:
        """Read the next seeds' recommendations: candidates for the pool and,
        breadth-first, new seeds for later."""
        state, worked = self.state, False
        fresh = [seed for seed in state.frontier if seed not in self._seen_seeds]
        for seed in fresh[:RECS_PER_REQUEST]:
            if self.steps >= MAX_STEPS:
                break
            self._seen_seeds.add(seed)
            self._sync()
            self.steps += 1
            recs = self.catalog.recs_of(seed)
            self._sync()
            if recs is None:
                continue
            worked = True
            top = max((r for r, _ in recs), default=0) or 1
            left = False
            for rating, media in recs:
                if not isinstance(media, dict) or not isinstance(media.get("id"), int):
                    continue
                if not self.gate.seedable(media):
                    continue
                mid = media["id"]
                if (
                    mid != seed
                    and mid not in state.frontier
                    and mid not in state.expanded
                    and len(state.frontier) < FRONTIER_MAX
                ):
                    state.frontier.append(mid)
                if self.gate.eligible(media):
                    left = True
                    self._add(media, "recs", rating / top)
            state.frontier.remove(seed)
            # A seed with cards still to show goes to the back of the line, so
            # one rich seed cannot starve the others.
            (state.frontier if left else state.expanded).append(seed)
        del state.expanded[:-EXPANDED_MAX]
        return worked

    def _lane(self, lane: Lane) -> bool:
        """Offer ``lane``'s cards: the current page and, while it has fewer
        than a page's worth to show, the pages after it.

        The lane's position stays at the first page that still has something to
        show, so a card on a later page is not skipped for want of a look; it
        moves past a page only when that page has nothing left (everything on
        it served, refused or filtered), and ends when AniList has no more."""
        state = self.state.lanes
        page = state.get(lane.key, 1)
        if page < 0:
            return False
        origin = "explore" if lane.role == "explore" else "fit"
        first: int | None = None  # the first page with something to show
        found, worked = 0, False
        while self.steps < MAX_STEPS and found < self.limit:
            if page > MAX_LANE_PAGE:
                break
            self._sync()
            self.steps += 1
            media = self.catalog.listing(lane.args, page)
            self._sync()
            if media is None:
                break  # not in hand right now: neither the end nor progress
            worked = True
            if not media:
                if first is None:
                    state[lane.key] = -1
                    return True
                break
            fresh = [m for m in media if isinstance(m, dict) and self.gate.eligible(m)]
            for m in fresh:
                self._add(m, origin)
            if fresh and first is None:
                first = page
            found += len(fresh)
            page += 1
        if first is not None:
            state[lane.key] = first
        elif worked:
            state[lane.key] = -1 if page > MAX_LANE_PAGE else page
        return worked

    def _open(self, lanes: list[Lane]) -> list[Lane]:
        return [lane for lane in lanes if self.state.lanes.get(lane.key, 1) >= 0]

    def _order(self, lanes: list[Lane], offset: int) -> list[Lane]:
        """The lanes still open, starting somewhere different each page so no
        lane is always the one left unvisited."""
        live = self._open(lanes)
        if not live:
            return []
        start = offset % len(live)
        return live[start:] + live[:start]

    # the walk ---------------------------------------------------------------

    def _counts(self) -> tuple[int, int]:
        exploit = sum(1 for c in self.pool.values() if matches_profile(c.media, self.spec))
        return exploit, len(self.pool) - exploit

    def run(self) -> Walk:
        """Visit seeds and lanes, a few of each kind per round, until the page
        is stocked (twice what it needs on each side) or there is nothing left
        this request can look at."""
        n = self.state.n
        queues = {
            "fit": self._order(self.fit, n * FIT_PER_REQUEST),
            "trend": self._order(self.trend, n),
            "explore": self._order(self.explore, n),
        }
        take = {"fit": FIT_PER_REQUEST, "trend": 1, "explore": 1}
        want_exploit = self.limit * 2
        want_explore = max(2, math.ceil(self.limit * self.spec.explore_ratio) * 2)
        while self.steps < MAX_STEPS and not self.failed:
            worked = False
            if any(seed not in self._seen_seeds for seed in self.state.frontier):
                worked |= self._recs()
            for kind, queue in queues.items():
                for lane in queue[: take[kind]]:
                    worked |= self._lane(lane)
                del queue[: take[kind]]
            exploit, explore = self._counts()
            more_exploit = (
                queues["fit"] or queues["trend"]
                or any(seed not in self._seen_seeds for seed in self.state.frontier)
            )
            exploit_ok = exploit >= want_exploit or not more_exploit
            explore_ok = explore >= want_explore or not queues["explore"]
            if exploit_ok and explore_ok:
                break
            if not worked and not (queues["fit"] or queues["trend"] or queues["explore"]):
                break
        self.catalog.offline = False
        exhausted = (
            not self.pool
            and not self.failed
            and not self.state.frontier
            and not self._open(self.fit)
            and not self._open(self.trend)
            and not self._open(self.explore)
        )
        return Walk(self.pool, self.state, self.failed, exhausted)


# --- picking a page -----------------------------------------------------------------------


@dataclass
class Scored:
    cand: Cand
    score: float
    #: Matches nothing of the owner's profile (``matches_profile``): the pool
    #: the exploration share is drawn from.
    off_profile: bool = False

    @property
    def id(self) -> int:
        return self.cand.id


def select(scored: list[Scored], limit: int, explore_ratio: float) -> list[Scored]:
    """The page: the best on-profile cards, with ``explore_ratio`` of the page
    drawn from the off-profile ones and spaced evenly among them. A short side
    is made up from the other."""
    exploit = sorted((s for s in scored if not s.off_profile), key=lambda s: (-s.score, s.id))
    explore = sorted((s for s in scored if s.off_profile), key=lambda s: (-s.score, s.id))
    want_explore = min(len(explore), int(round(limit * explore_ratio)))
    take_exploit = exploit[: limit - want_explore]
    take_explore = explore[:want_explore]
    short = limit - len(take_exploit) - len(take_explore)
    if short > 0:
        spare_explore = explore[len(take_explore) :]
        take_explore += spare_explore[:short]
        short = limit - len(take_exploit) - len(take_explore)
    if short > 0:
        take_exploit += exploit[len(take_exploit) : len(take_exploit) + short]
    page = list(take_exploit)
    total = len(take_exploit) + len(take_explore)
    for j, card in enumerate(take_explore):
        page.insert(min(len(page), int((j + 1) * total / (len(take_explore) + 1))), card)
    return page
