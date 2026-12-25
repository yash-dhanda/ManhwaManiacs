"""The "Discover for me" interview: its questions, their validation, and the
pure step that turns the answers into a feed spec.

Every question is skippable and every answer has a job. The catalogue below is
DATA: for each choice it says which AniList genre or tag it stands for, which
hard filter it sets or which ranking weight it moves. :func:`build_spec` reads
that data and nothing else, so the whole mapping from "what the owner said" to
"what the feed does" is one function that can be tested without a database or
a network (``tests/test_discover_interview.py``).

What each question does (the spec field it sets, and what ``discover_feed``
then does with it):

========================  ======================================================
formats, country          candidate scope: which AniList country/format pairs
                          every lane asks for, and a hard filter on the results
status, length, recency   hard filters (status and recency also narrow the
                          AniList query, so a page is not mostly rejects)
min_rating                hard filter (and ``averageScore_greater`` upstream)
genres_loved / _liked     candidate lanes + ranking weight (loved > liked)
genres_avoid              hard filter, whatever else is said
themes_loved, setting,    candidate lanes (one AniList tag each) + ranking weight
protagonist
mood, pacing, art_style   ranking weights (genre/tag proxies; AniList has no
                          mood, pacing or art-style facet); art_style is also
                          the taste's ``styles`` for the other AI surfaces
romance_level,            ranking weight, signed around the middle of the scale
action_level
violence_level            hard filter at 1-2, ranking weight at 4-5
deal_breakers             hard filter on the tags, genres and statuses they name
adult_comfort             hard filter that can only NARROW what the 18+ gate lets
                          through; it never reopens a closed gate
favourite_titles          seeds for "readers also liked" + taste seeds + liked
disliked_titles           not-interested + negative genre/tag affinity
discovery                 the share of every page drawn from off-profile lanes
popularity                AniList sort + a hard cap (hidden gems) + ranking weight
availability              hard filter: only titles one of the owner's sources has
========================  ======================================================

Tag names are AniList's. Where one could not be checked against the live tag
list it is still safe: an unknown tag matches nothing when scoring, and a lane
on it comes back empty from AniList and is retired after one request.
"""

from __future__ import annotations

import math
import re
from collections.abc import Iterable
from dataclasses import dataclass, field
from typing import Any

from core.errors import AppError
from services.taste_service import FORMATS, STYLES
from services.world_recs import ANILIST_GENRES

# --- question model --------------------------------------------------------------


@dataclass(frozen=True)
class Option:
    id: str
    label: str
    hint: str | None = None


@dataclass(frozen=True)
class Scale:
    min: int
    max: int
    low: str
    high: str


@dataclass(frozen=True)
class Question:
    id: str
    group: str
    prompt: str
    kind: str  # single | multi | scale | text
    priority: int
    options: tuple[Option, ...] = ()
    scale: Scale | None = None
    max_choices: int | None = None
    max_text: int | None = None
    #: Genre/tag names that, once the swipes lean hard on them, make this the
    #: next thing worth asking (``adaptive_next``).
    adapts: tuple[str, ...] = ()

    def public(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "group": self.group,
            "prompt": self.prompt,
            "kind": self.kind,
            "options": [
                {"id": o.id, "label": o.label, "hint": o.hint} for o in self.options
            ],
            "scale": (
                {
                    "min": self.scale.min,
                    "max": self.scale.max,
                    "low": self.scale.low,
                    "high": self.scale.high,
                }
                if self.scale
                else None
            ),
            "max_choices": self.max_choices,
            "max_text": self.max_text,
            "priority": self.priority,
        }


MAX_TEXT_CHARS = 200
MAX_TITLE_CHARS = 80
SCALE = Scale(1, 5, "Rarely", "Lots")

# --- the data the options stand for ---------------------------------------------

#: id -> (label, hint, lane tag, tags that count as matching)
THEMES: dict[str, tuple[str, str | None, str, tuple[str, ...]]] = {
    "regression": ("Regression", "A second chance at the same life", "Time Manipulation",
                   ("Regression", "Time Manipulation", "Time Loop")),
    "murim": ("Murim / martial arts", "Sects, masters and the strongest fist", "Martial Arts",
              ("Martial Arts", "Wuxia", "Cultivation")),
    "system": ("System / leveling", "Stats, ranks and quests", "Video Games",
               ("Video Games", "Virtual World", "Dungeon")),
    "isekai": ("Isekai", "Another world", "Isekai", ("Isekai",)),
    "reincarnation": ("Reincarnation", "Born again", "Reincarnation", ("Reincarnation",)),
    "revenge": ("Revenge", None, "Revenge", ("Revenge",)),
    "villainess": ("Villainess / romance fantasy", "Court intrigue and a doomed noble",
                   "Villainess", ("Villainess", "Royal Affairs")),
    "school": ("School / academy", None, "School", ("School", "Boarding School")),
    "tower": ("Tower / dungeon", "Climbing floor by floor", "Dungeon", ("Dungeon", "Tower")),
    "game_world": ("Trapped in a game", None, "Virtual World",
                   ("Virtual World", "Video Games", "Death Game")),
    "overpowered": ("Overpowered lead", "Already the strongest", "Super Power",
                    ("Super Power", "Overpowered Protagonist")),
    "underdog": ("Underdog's rise", "From the bottom up", "Coming of Age",
                 ("Coming of Age", "Bullying")),
    "cultivation": ("Cultivation", None, "Cultivation", ("Cultivation",)),
    "survival": ("Survival", None, "Survival", ("Survival", "Death Game")),
    "post_apocalyptic": ("Post-apocalyptic", None, "Post-Apocalyptic", ("Post-Apocalyptic",)),
    "crime": ("Crime", "Gangs and detectives", "Crime", ("Crime", "Detective", "Gangs")),
}

#: id -> (label, hint, genres, tags)
MOODS: dict[str, tuple[str, str | None, tuple[str, ...], tuple[str, ...]]] = {
    "dark": ("Dark", "Grim and heavy", ("Horror", "Psychological", "Thriller"),
             ("Tragedy", "Gore")),
    "wholesome": ("Wholesome", "Warm and kind", ("Slice of Life", "Comedy"),
                  ("Iyashikei", "Found Family")),
    "funny": ("Funny", None, ("Comedy",), ("Parody", "Slapstick")),
    "intense": ("Intense", "Edge-of-seat", ("Action", "Thriller"), ("Survival", "Death Game")),
    "emotional": ("Emotional", "Made to cry", ("Drama",), ("Tragedy", "Coming of Age")),
    "mind_games": ("Mind games", "Schemes and twists", ("Psychological", "Mystery"),
                   ("Conspiracy", "Detective", "Gambling")),
    "chill": ("Chill", "Easy to sink into", ("Slice of Life",), ("Iyashikei",)),
}

#: id -> (label, hint, genre weights, tag weights)
PACING: dict[str, tuple[str, str | None, dict[str, float], dict[str, float]]] = {
    "slow": ("Slow burn", "Takes its time",
             {"slice of life": 1.0, "drama": 1.0, "psychological": 0.6}, {"iyashikei": 0.8}),
    "steady": ("Steady", "A bit of both",
               {"drama": 0.5, "adventure": 0.5}, {}),
    "fast": ("Fast", "Always something happening",
             {"action": 1.0, "thriller": 1.0, "adventure": 0.6}, {"battle royale": 0.6}),
}

#: id -> (label, hint, tags, genres, statuses it rules out)
DEAL_BREAKERS: dict[str, tuple[str, str | None, tuple[str, ...], tuple[str, ...], tuple[str, ...]]] = {
    "harem": ("Harem", None, ("Harem", "Reverse Harem"), (), ()),
    "love_triangle": ("Love triangle", None, ("Love Triangle",), (), ()),
    "cheating": ("Cheating", None, ("Cheating", "Netorare"), (), ()),
    "tragic_ending": ("Tragic ending", "Tragedy tag", ("Tragedy",), (), ()),
    "hiatus_prone": ("Hiatus-prone", "On hiatus or cancelled", (), (), ("HIATUS", "CANCELLED")),
    "torture": ("Torture", None, ("Torture",), (), ()),
    "gore": ("Gore", None, ("Gore", "Body Horror"), (), ()),
    "sexual_violence": ("Sexual violence", None, ("Rape",), (), ()),
    "bullying": ("Bullying", None, ("Bullying",), (), ()),
}

#: id -> (label, hint, tags, genres)
SETTINGS: dict[str, tuple[str, str | None, tuple[str, ...], tuple[str, ...]]] = {
    "modern": ("Modern day", None, ("Urban", "Urban Fantasy", "Office Lady"), ()),
    "historical": ("Historical / medieval", None, ("Historical", "Medieval", "Royal Affairs"), ()),
    "fantasy_world": ("Fantasy world", None, ("Magic",), ("Fantasy",)),
    "sci_fi": ("Sci-fi / future", None, ("Space", "Cyberpunk"), ("Sci-Fi",)),
    "school": ("School", None, ("School",), ()),
    "apocalypse": ("Post-apocalypse", None, ("Post-Apocalyptic",), ()),
}

#: id -> (label, tags)
PROTAGONISTS: dict[str, tuple[str, tuple[str, ...]]] = {
    "male": ("Male lead", ("Male Protagonist",)),
    "female": ("Female lead", ("Female Protagonist",)),
    "ensemble": ("Ensemble cast", ("Ensemble Cast", "Multiple Protagonists")),
    "any": ("No preference", ()),
}

#: Art style -> soft hints (AniList has no art-style facet): the country it is
#: usually drawn in, genres and tags it tends to go with, and "old" for a look
#: that mostly belongs to older series.
STYLE_HINTS: dict[str, dict[str, Any]] = {
    "painted": {"countries": ("KR",), "genres": ("Fantasy", "Drama")},
    "cel": {"countries": ("JP",), "genres": ("Action", "Adventure")},
    "screentone": {"countries": ("JP",), "genres": ("Drama", "Psychological")},
    "manhua-3d": {"countries": ("CN",), "tags": ("Cultivation", "Martial Arts")},
    "sketch": {"genres": ("Slice of Life",), "tags": ("Iyashikei",)},
    "retro": {"old": True},
    "pastel": {"genres": ("Romance", "Slice of Life")},
    "noir": {"genres": ("Mystery", "Thriller", "Psychological")},
    "chibi": {"genres": ("Comedy",)},
    "watercolour": {"genres": ("Romance", "Slice of Life")},
    "dark-realism": {"genres": ("Horror", "Thriller", "Drama"), "tags": ("Gore",)},
}
_STYLE_LABELS = {
    "painted": "Painted", "cel": "Clean cel shading", "screentone": "Screentone",
    "manhua-3d": "3D manhua", "sketch": "Sketchy", "retro": "Retro", "pastel": "Pastel",
    "noir": "Noir", "chibi": "Chibi", "watercolour": "Watercolour",
    "dark-realism": "Dark realism",
}

#: length id -> (label, hint, min chapters, max chapters)
LENGTHS: dict[str, tuple[str, str | None, int | None, int | None]] = {
    "short": ("Short", "Under 30 chapters", None, 29),
    "medium": ("Medium", "30 to 99 chapters", 30, 99),
    "long": ("Long", "100 to 299 chapters", 100, 299),
    "epic": ("Epic", "300+ chapters", 300, None),
    "any": ("Any length", None, None, None),
}

#: Years back that count as "recent", and as far enough back to be a classic.
RECENT_YEARS = 3
CLASSIC_YEARS = 10

#: Tags the violence question rules out at 1-2 (and genres at 1).
VIOLENT_TAGS = ("Gore", "Violence", "Torture", "Body Horror")
VIOLENT_GENRES_AT_ONE = ("Horror",)

#: Popularity above which a series is not a "hidden gem" (AniList's popularity
#: is how many users keep it on a list).
GEM_POPULARITY_MAX = 30000

#: Countries "other" stands for, as AniList codes.
OTHER_COUNTRIES = ("TW", "US", "TH")
COUNTRY_CODES = {"korea": ("KR",), "japan": ("JP",), "china": ("CN",), "other": OTHER_COUNTRIES}
_FORMAT_COUNTRY = {"manhwa": "KR", "manga": "JP", "manhua": "CN"}
COMIC_FORMATS = ("MANGA", "ONE_SHOT")

#: The genres a question may offer; AniList's own facet minus its adult one,
#: which is the adult-comfort question's business and the gate's.
_GENRES = tuple(g for g in ANILIST_GENRES if g != "Hentai")
_GENRE_OPTIONS = tuple(Option(g, g) for g in _GENRES)


def _opts(table: dict[str, tuple[Any, ...]]) -> tuple[Option, ...]:
    return tuple(Option(k, v[0], v[1]) for k, v in table.items())


def _q(*args: Any, **kw: Any) -> Question:
    return Question(*args, **kw)


QUESTIONS: tuple[Question, ...] = (
    # --- the basics
    _q("formats", "Basics", "What do you want to read?", "multi", 1,
       options=(Option("manhwa", "Manhwa", "Korean webtoons"), Option("manga", "Manga", "Japanese"),
                Option("manhua", "Manhua", "Chinese"), Option("novel", "Novels", "Web and light novels")),
       max_choices=4),
    _q("country", "Basics", "Where should it come from?", "multi", 21,
       options=(Option("korea", "Korea"), Option("japan", "Japan"), Option("china", "China"),
                Option("other", "Elsewhere", "Taiwan, Thailand, the West")),
       max_choices=4),
    _q("status", "Basics", "Finished or still coming out?", "single", 7,
       options=(Option("completed_only", "Completed only", "I want an ending"),
                Option("ongoing_ok", "Either is fine"),
                Option("ongoing_only", "Still releasing", "I want to keep up"))),
    _q("length", "Basics", "How long a read?", "single", 10,
       options=tuple(Option(k, v[0], v[1]) for k, v in LENGTHS.items())),
    _q("recency", "Basics", "New or old?", "single", 22,
       options=(Option("recent", "Recent", "Started in the last few years"),
                Option("any", "Any time"),
                Option("classics", "Classics", "A decade old or more"))),
    # --- genres
    _q("genres_loved", "Genres", "Which genres do you love?", "multi", 2,
       options=_GENRE_OPTIONS, max_choices=5),
    _q("genres_liked", "Genres", "Which genres are you happy to try?", "multi", 15,
       options=_GENRE_OPTIONS, max_choices=6),
    _q("genres_avoid", "Genres", "Which genres should never show up?", "multi", 3,
       options=_GENRE_OPTIONS, max_choices=6),
    # --- themes
    _q("themes_loved", "Themes", "Which story hooks pull you in?", "multi", 4,
       options=_opts(THEMES), max_choices=5),
    _q("setting", "Themes", "Where should it take place?", "multi", 25,
       options=_opts(SETTINGS), max_choices=3),
    _q("protagonist", "Themes", "Who is the lead?", "single", 19,
       options=tuple(Option(k, v[0]) for k, v in PROTAGONISTS.items()),
       adapts=("Male Protagonist", "Female Protagonist")),
    # --- mood and story
    _q("mood", "Mood", "What mood are you after?", "multi", 6,
       options=_opts(MOODS), max_choices=3),
    _q("pacing", "Story", "How fast should a story move?", "single", 9,
       options=_opts(PACING)),
    _q("romance_level", "Story", "How much romance?", "scale", 11, scale=SCALE,
       adapts=("Romance", "Love Triangle", "Harem")),
    _q("action_level", "Story", "How much action?", "scale", 12, scale=SCALE,
       adapts=("Action", "Martial Arts")),
    _q("violence_level", "Story", "How much violence can you take?", "scale", 14,
       scale=Scale(1, 5, "Keep it clean", "Bring it on"),
       adapts=("Gore", "Violence", "Horror", "Torture")),
    # --- look
    _q("art_style", "Look", "Which art styles draw you in?", "multi", 24,
       options=tuple(Option(s, _STYLE_LABELS[s]) for s in STYLES), max_choices=3),
    # --- limits
    _q("deal_breakers", "Limits", "Anything that is a deal-breaker?", "multi", 13,
       options=_opts(DEAL_BREAKERS), max_choices=9,
       adapts=("Harem", "Love Triangle", "Cheating", "Tragedy", "Torture", "Bullying")),
    _q("adult_comfort", "Limits", "How do you feel about adult content?", "single", 20,
       options=(Option("none", "None", "Nothing suggestive"),
                Option("mild", "A little", "Suggestive is fine, nothing explicit"),
                Option("open", "Fine with it", "Whatever your 18+ setting allows")),
       adapts=("Ecchi",)),
    # --- titles
    _q("favourite_titles", "Titles", "What are your all-time favourites?", "text", 5, max_text=5),
    _q("disliked_titles", "Titles", "What did you drop or dislike?", "text", 16, max_text=5),
    # --- discovery
    _q("discovery", "Discovery", "How adventurous should the deck be?", "single", 8,
       options=(Option("safe", "Play it safe", "Mostly what I already like"),
                Option("mix", "A mix"),
                Option("surprise", "Surprise me", "Lots of things I would not pick"))),
    _q("popularity", "Discovery", "Famous or off the beaten path?", "single", 17,
       options=(Option("gems", "Hidden gems", "Good and lesser known"),
                Option("known", "Well known", "What everyone is reading"),
                Option("any", "Don't mind"))),
    _q("min_rating", "Discovery", "How good does it have to be?", "single", 23,
       options=(Option("any", "Any rating"), Option("6", "6 / 10 or better"),
                Option("7", "7 / 10 or better"), Option("8", "8 / 10 or better"))),
    _q("availability", "Discovery", "Only what you can read right now?", "single", 18,
       options=(Option("mine_only", "Only on my sources", "Every card is openable"),
                Option("anywhere", "Anywhere", "Tell me where to find it"))),
)

BY_ID: dict[str, Question] = {q.id: q for q in QUESTIONS}
TOTAL = len(QUESTIONS)
#: The write-through targets: interview answers that ARE onboarding fields.
GENRE_QUESTIONS = ("genres_loved", "genres_liked", "genres_avoid")
TEXT_QUESTIONS = ("favourite_titles", "disliked_titles")


def _invalid(message: str) -> AppError:
    return AppError(message, code="taste_invalid", status_code=422)


# --- validation ------------------------------------------------------------------

_SPACES = re.compile(r"\s+")


def titles_in(text: str | None) -> list[str]:
    """The titles in a text answer: split on commas and newlines, whitespace
    squeezed, repeats (any case) dropped."""
    out: list[str] = []
    for part in re.split(r"[,\n]", text or ""):
        title = _SPACES.sub(" ", part).strip()
        if title and title.casefold() not in {t.casefold() for t in out}:
            out.append(title)
    return out


def check_value(question: Question, value: Any) -> Any:
    """``value`` as it will be stored, or a 422 ``taste_invalid``. ``None``
    clears the answer and is handled by the caller."""
    kind = question.kind
    if kind == "single":
        if not isinstance(value, str) or value not in {o.id for o in question.options}:
            raise _invalid(f"Unknown choice for {question.id}.")
        return value
    if kind == "multi":
        if not isinstance(value, list) or not all(isinstance(v, str) for v in value):
            raise _invalid(f"{question.id} takes a list of choices.")
        known = {o.id for o in question.options}
        if any(v not in known for v in value):
            raise _invalid(f"Unknown choice for {question.id}.")
        unique = list(dict.fromkeys(value))
        if len(unique) > (question.max_choices or len(known)):
            raise _invalid(f"Pick at most {question.max_choices} for {question.id}.")
        return unique
    if kind == "scale":
        scale = question.scale
        assert scale is not None
        if isinstance(value, bool) or not isinstance(value, int) or not scale.min <= value <= scale.max:
            raise _invalid(f"{question.id} takes a whole number from {scale.min} to {scale.max}.")
        return value
    if not isinstance(value, str) or len(value) > MAX_TEXT_CHARS:
        raise _invalid(f"{question.id} takes text of at most {MAX_TEXT_CHARS} characters.")
    titles = titles_in(value)
    if len(titles) > (question.max_text or 5):
        raise _invalid(f"List at most {question.max_text} titles for {question.id}.")
    if any(len(t) > MAX_TITLE_CHARS for t in titles):
        raise _invalid(f"A title in {question.id} is too long.")
    return ", ".join(titles)


def apply_patch(
    answers: dict[str, Any],
    skipped: list[str],
    patch_answers: dict[str, Any],
    patch_skipped: list[str],
) -> tuple[dict[str, Any], list[str]]:
    """The stored answers and skips after one PUT.

    An answer replaces the old one and ends a skip; ``null`` (or an empty text)
    puts the question back to unasked. ``skipped`` ids are added to the skips
    unless the same body answers them. Raises 422 for an unknown id or a bad
    value; nothing is applied then."""
    for qid in [*patch_answers, *patch_skipped]:
        if qid not in BY_ID:
            raise _invalid(f"Unknown question {str(qid)[:40]!r}.")
    new_answers = dict(answers)
    new_skipped = [s for s in skipped if s in BY_ID]
    for qid, value in patch_answers.items():
        question = BY_ID[qid]
        if value is None or (question.kind == "text" and isinstance(value, str) and not value.strip()):
            new_answers.pop(qid, None)
            new_skipped = [s for s in new_skipped if s != qid]
            continue
        new_answers[qid] = check_value(question, value)
        new_skipped = [s for s in new_skipped if s != qid]
    for qid in patch_skipped:
        if qid not in patch_answers or patch_answers[qid] is None:
            if qid not in new_answers and qid not in new_skipped:
                new_skipped.append(qid)
    return new_answers, new_skipped


# --- the view --------------------------------------------------------------------


def next_question(answers: dict[str, Any], skipped: Iterable[str]) -> Question | None:
    """The first question neither answered nor skipped, by priority."""
    gone = set(answers) | set(skipped)
    left = [q for q in QUESTIONS if q.id not in gone]
    return min(left, key=lambda q: q.priority) if left else None


#: How far a genre/tag affinity (see :func:`affinities`) must lean, either way,
#: for the question about it to jump the queue.
ADAPT_THRESHOLD = 0.45


def adaptive_next(
    answers: dict[str, Any],
    skipped: Iterable[str],
    genre_aff: dict[str, float],
    tag_aff: dict[str, float],
) -> Question | None:
    """The follow-up the deck slots in: a question the swipes have made
    relevant (the owner keeps refusing romance: ask how much romance) ahead of
    the plain priority order, else the next by priority."""
    gone = set(answers) | set(skipped)
    left = [q for q in QUESTIONS if q.id not in gone]
    if not left:
        return None

    def pull(q: Question) -> float:
        return max(
            (
                abs(aff.get(name.casefold(), 0.0))
                for name in q.adapts
                for aff in (genre_aff, tag_aff)
            ),
            default=0.0,
        )

    hot = [q for q in left if pull(q) >= ADAPT_THRESHOLD]
    if hot:
        return max(hot, key=lambda q: (pull(q), -q.priority))
    return min(left, key=lambda q: q.priority)


def view(answers: dict[str, Any], skipped: list[str]) -> dict[str, Any]:
    """The ``GET``/``PUT /discover/interview`` body."""
    nxt = next_question(answers, skipped)
    return {
        "questions": [q.public() for q in QUESTIONS],
        "answers": {q.id: answers[q.id] for q in QUESTIONS if q.id in answers},
        "skipped": [q.id for q in QUESTIONS if q.id in skipped and q.id not in answers],
        "answered": sum(1 for q in QUESTIONS if q.id in answers),
        "total": TOTAL,
        "next_id": nxt.id if nxt else None,
    }


# --- learned affinities ------------------------------------------------------------

#: What each verdict says about the genres and tags of the card it was given to.
ACTION_WEIGHT = {"start_reading": 1.0, "already_read": 0.8, "not_interested": -1.0}
#: Weights of the interview's own title answers.
FAVOURITE_WEIGHT = 1.0
DISLIKED_WEIGHT = -0.8


def affinities(
    entries: Iterable[tuple[float, Iterable[str], Iterable[str]]],
) -> tuple[dict[str, float], dict[str, float]]:
    """``(genre -> affinity, tag -> affinity)``, each in (-1, 1).

    ``entries`` are ``(weight, genres, tags)``: one per swipe or per resolved
    title. Weights add per name and are squashed with ``tanh(sum / 3)``, so
    one verdict leans a little, three agreeing ones lean hard, and a hundred
    cannot push past 1 (nor drown a later change of heart by sheer count)."""
    genre_sum: dict[str, float] = {}
    tag_sum: dict[str, float] = {}
    for weight, genres, tags in entries:
        for name in genres:
            key = str(name).strip().casefold()
            if key:
                genre_sum[key] = genre_sum.get(key, 0.0) + weight
        for name in tags:
            key = str(name).strip().casefold()
            if key:
                tag_sum[key] = tag_sum.get(key, 0.0) + weight
    squash = lambda sums: {k: round(math.tanh(v / 3), 4) for k, v in sums.items() if v}  # noqa: E731
    return squash(genre_sum), squash(tag_sum)


# --- the feed spec -----------------------------------------------------------------


@dataclass(frozen=True)
class Scope:
    """One AniList country/format pair a lane asks for."""

    country: str | None
    formats: tuple[str, ...]

    def matches(self, country: str | None, fmt: str | None) -> bool:
        return (self.country is None or self.country == country) and fmt in self.formats


@dataclass(frozen=True)
class FeedSpec:
    gate_open: bool = False
    adult_comfort: str = "open"
    scopes: tuple[Scope, ...] = ()
    #: Genres (as AniList spells them) in the order lanes are built; the sets
    #: below are the casefolded views the filters and the scorer use.
    loved_order: tuple[str, ...] = ()
    liked_order: tuple[str, ...] = ()
    loved: frozenset[str] = frozenset()
    liked: frozenset[str] = frozenset()
    avoid: frozenset[str] = frozenset()
    #: Tag lanes, in priority order, and the tags that count as "this theme".
    tag_lanes: tuple[str, ...] = ()
    genre_lanes_extra: tuple[str, ...] = ()
    theme_tags: frozenset[str] = frozenset()
    setting_tags: frozenset[str] = frozenset()
    setting_genres: frozenset[str] = frozenset()
    protagonist_tags: frozenset[str] = frozenset()
    mood_genres: frozenset[str] = frozenset()
    mood_tags: frozenset[str] = frozenset()
    pacing_genres: tuple[tuple[str, float], ...] = ()
    pacing_tags: tuple[tuple[str, float], ...] = ()
    style_countries: frozenset[str] = frozenset()
    style_genres: frozenset[str] = frozenset()
    style_tags: frozenset[str] = frozenset()
    style_old: bool = False
    romance_level: int | None = None
    action_level: int | None = None
    violence_level: int | None = None
    avoid_tags: frozenset[str] = frozenset()
    avoid_genres_hard: frozenset[str] = frozenset()
    avoid_statuses: frozenset[str] = frozenset()
    status_allowed: frozenset[str] | None = None
    chapters_min: int | None = None
    chapters_max: int | None = None
    year_min: int | None = None
    year_max: int | None = None
    min_score: int | None = None  # 0-100, AniList's scale
    popularity: str = "any"
    available_only: bool = False
    explore_ratio: float = 0.25
    seed_ids: tuple[int, ...] = ()
    genre_aff: dict[str, float] = field(default_factory=dict)
    tag_aff: dict[str, float] = field(default_factory=dict)
    #: How much the deck has to go on, 0 (nothing) to 1.
    signal: float = 0.0

    def server_filters(self) -> dict[str, Any]:
        """The parts of the spec AniList can apply for us, in the few coarse
        values that keep cached pages shared between answers."""
        out: dict[str, Any] = {}
        if self.status_allowed:
            out["status_in"] = sorted(self.status_allowed)
        if self.min_score:
            out["min_score"] = self.min_score
        if self.year_min:
            out["started_after"] = self.year_min * 10000 - 1
        if self.year_max:
            out["started_before"] = (self.year_max + 1) * 10000
        if self.popularity == "gems":
            out["pop_max"] = GEM_POPULARITY_MAX
        if not self.adult_allowed:
            out["adult"] = False
        return out

    @property
    def adult_allowed(self) -> bool:
        """Whether adult-flagged series may be offered at all: an open gate AND
        a comfort of "open". "Mild" and "none" refuse them whatever the gate
        says; no answer here can open a closed gate."""
        return self.gate_open and self.adult_comfort == "open"


def _folded(*groups: Iterable[str]) -> frozenset[str]:
    return frozenset(str(n).casefold() for group in groups for n in group)


def explore_ratio(discovery: str | None, signal: float) -> float:
    """Share of a page drawn from off-profile lanes: the owner's appetite, but
    never less than half of what is missing when the deck knows little (with
    nothing to go on, half the page is a guess either way)."""
    base = {"safe": 0.1, "mix": 0.25, "surprise": 0.55}.get(discovery or "mix", 0.25)
    return round(max(base, 0.5 * (1.0 - signal)), 3)


def build_spec(
    answers: dict[str, Any],
    *,
    taste: dict[str, Any] | None = None,
    genre_aff: dict[str, float] | None = None,
    tag_aff: dict[str, float] | None = None,
    seed_ids: Iterable[int] = (),
    positive_swipes: int = 0,
    gate_open: bool = False,
    novels_enabled: bool = False,
    year: int = 2026,
) -> FeedSpec:
    """Answers (+ the onboarding taste, + what the swipes taught) -> a spec.

    Pure. The onboarding taste is read as well as the interview because the
    interview writes THROUGH to it: a profile that answered onboarding but not
    the interview is just as well described."""
    taste = taste or {}
    taste_genres = taste.get("genres") or {}
    seed_list = list(dict.fromkeys(int(i) for i in seed_ids))

    def genres_of(question_id: str, weight: int) -> list[str]:
        mine = [g for g in answers.get(question_id) or [] if g in _GENRES]
        theirs = [g for g, w in taste_genres.items() if w == weight and g in _GENRES]
        return list(dict.fromkeys(mine + theirs))

    loved_order = genres_of("genres_loved", 2)
    liked_order = [g for g in genres_of("genres_liked", 1) if g not in loved_order]
    avoid_order = genres_of("genres_avoid", -1)
    avoid = _folded(avoid_order)
    # A genre both loved and avoided is avoided: never showing a refused genre
    # outranks wanting one.
    loved_order = [g for g in loved_order if g.casefold() not in avoid]
    liked_order = [g for g in liked_order if g.casefold() not in avoid]

    # --- scope
    chosen = [f for f in (answers.get("formats") or taste.get("formats") or []) if f in FORMATS]
    if not novels_enabled:
        chosen = [f for f in chosen if f != "novel"]
    if not chosen:
        chosen = [f for f in FORMATS if f != "novel" or novels_enabled]
    countries: set[str] = set()
    for c in answers.get("country") or []:
        countries.update(COUNTRY_CODES.get(c, ()))
    comic_countries = [_FORMAT_COUNTRY[f] for f in chosen if f in _FORMAT_COUNTRY]
    scopes: list[Scope] = []
    if countries:
        narrowed = [c for c in comic_countries if c in countries]
        for c in narrowed or ([] if chosen == ["novel"] else sorted(countries)):
            scopes.append(Scope(c, COMIC_FORMATS))
        if "novel" in chosen:
            scopes.extend(Scope(c, ("NOVEL",)) for c in sorted(countries))
    else:
        scopes.extend(Scope(c, COMIC_FORMATS) for c in comic_countries)
        if "novel" in chosen:
            scopes.append(Scope(None, ("NOVEL",)))

    # --- themes, settings, protagonist, mood: lanes and matching tags
    themes = [t for t in answers.get("themes_loved") or [] if t in THEMES]
    settings = [s for s in answers.get("setting") or [] if s in SETTINGS]
    moods = [m for m in answers.get("mood") or [] if m in MOODS]
    protagonist = answers.get("protagonist")
    protagonist_tags = PROTAGONISTS.get(protagonist, ("", ()))[1] if protagonist else ()
    tag_lanes = list(dict.fromkeys(
        [THEMES[t][2] for t in themes]
        + list(protagonist_tags[:1])
        + [SETTINGS[s][2][0] for s in settings if SETTINGS[s][2]]
    ))
    genre_lanes_extra = tuple(dict.fromkeys(
        [g for s in settings for g in SETTINGS[s][3][:1]]
        + [MOODS[m][2][0] for m in moods]
    ))

    # --- pacing and style
    pacing = PACING.get(answers.get("pacing") or "")
    styles = [s for s in answers.get("art_style") or taste.get("styles") or [] if s in STYLE_HINTS]
    hints = [STYLE_HINTS[s] for s in styles]

    # --- limits
    breakers = [b for b in answers.get("deal_breakers") or [] if b in DEAL_BREAKERS]
    avoid_tags = [t for b in breakers for t in DEAL_BREAKERS[b][2]]
    avoid_hard_genres = [g for b in breakers for g in DEAL_BREAKERS[b][3]]
    violence = answers.get("violence_level")
    if isinstance(violence, int) and violence <= 2:
        avoid_tags += list(VIOLENT_TAGS)
        if violence <= 1:
            avoid_hard_genres += list(VIOLENT_GENRES_AT_ONE)
    # Unanswered means "whatever the gate allows"; an answer only narrows.
    comfort = answers.get("adult_comfort") or "open"
    if comfort == "none":
        avoid_hard_genres += ["Ecchi", "Hentai"]
    elif comfort == "mild":
        avoid_hard_genres.append("Hentai")
    status = answers.get("status")
    length = LENGTHS.get(answers.get("length") or "any", (None, None, None, None))
    recency = answers.get("recency")
    min_rating = answers.get("min_rating")
    popularity = answers.get("popularity") or "any"

    signal = min(
        1.0,
        (
            len(loved_order) + 0.5 * len(liked_order) + len(themes) + len(settings)
            + len(seed_list) * 0.5 + positive_swipes * 0.25
        )
        / 6.0,
    )
    return FeedSpec(
        gate_open=gate_open,
        adult_comfort=comfort,
        scopes=tuple(scopes),
        loved_order=tuple(loved_order),
        liked_order=tuple(liked_order),
        loved=_folded(loved_order),
        liked=_folded(liked_order),
        avoid=avoid,
        tag_lanes=tuple(tag_lanes),
        genre_lanes_extra=genre_lanes_extra,
        theme_tags=_folded(*(THEMES[t][3] for t in themes)),
        setting_tags=_folded(*(SETTINGS[s][2] for s in settings)),
        setting_genres=_folded(*(SETTINGS[s][3] for s in settings)),
        protagonist_tags=_folded(protagonist_tags),
        mood_genres=_folded(*(MOODS[m][2] for m in moods)),
        mood_tags=_folded(*(MOODS[m][3] for m in moods)),
        pacing_genres=tuple(pacing[2].items()) if pacing else (),
        pacing_tags=tuple(pacing[3].items()) if pacing else (),
        style_countries=_folded(*(h.get("countries", ()) for h in hints)),
        style_genres=_folded(*(h.get("genres", ()) for h in hints)),
        style_tags=_folded(*(h.get("tags", ()) for h in hints)),
        style_old=any(h.get("old") for h in hints),
        romance_level=answers.get("romance_level"),
        action_level=answers.get("action_level"),
        violence_level=violence if isinstance(violence, int) else None,
        avoid_tags=_folded(avoid_tags),
        avoid_genres_hard=_folded(avoid_hard_genres),
        avoid_statuses=_folded(*(DEAL_BREAKERS[b][4] for b in breakers)) if breakers else frozenset(),
        status_allowed={"completed_only": frozenset({"FINISHED"}),
                        "ongoing_only": frozenset({"RELEASING"})}.get(status or ""),
        chapters_min=length[2],
        chapters_max=length[3],
        year_min=year - RECENT_YEARS if recency == "recent" else None,
        year_max=year - CLASSIC_YEARS if recency == "classics" else None,
        min_score=int(min_rating) * 10 if min_rating in ("6", "7", "8") else None,
        popularity=popularity,
        available_only=answers.get("availability") == "mine_only",
        explore_ratio=explore_ratio(answers.get("discovery"), signal),
        seed_ids=tuple(seed_list),
        genre_aff=dict(genre_aff or {}),
        tag_aff=dict(tag_aff or {}),
        signal=round(signal, 3),
    )
