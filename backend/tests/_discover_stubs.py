"""A deterministic fake AniList for the Discover deck's tests.

Unlike ``_ai_stubs.FakeAniList`` it answers the deck's own listing queries, and
it applies the filters the real API would (country, format, genre, tag, adult,
status, rating, popularity, start year) over a catalogue the test fills, so a
test can say "the deck asks for Korean series" and check what it was sent as
well as what came back.
"""

from __future__ import annotations

import json
import re
from typing import Any

import httpx

from services import world_recs
from services.world_recs import match_key

PAGE = 30


def media(
    media_id: int,
    title: str | None = None,
    *,
    genres: tuple[str, ...] = ("Action", "Fantasy"),
    tags: tuple[str, ...] = (),
    country: str = "KR",
    fmt: str = "MANGA",
    status: str = "RELEASING",
    chapters: int | None = 80,
    score: int | None = 80,
    popularity: int | None = 10000,
    year: int | None = 2022,
    adult: bool = False,
    spoiler_tags: tuple[str, ...] = (),
) -> dict[str, Any]:
    title = title or f"Series {media_id}"
    return {
        "id": media_id,
        "title": {"romaji": title, "english": title, "native": None},
        "synonyms": [],
        "format": fmt,
        "countryOfOrigin": country,
        "status": status,
        "chapters": chapters,
        "averageScore": score,
        "genres": list(genres),
        "isAdult": adult,
        "coverImage": {"large": f"https://s4.anilist.co/{media_id}.jpg"},
        "siteUrl": f"https://anilist.co/manga/{media_id}",
        "externalLinks": [],
        "popularity": popularity,
        "startDate": {"year": year},
        "tags": [{"name": t, "rank": 80, "isMediaSpoiler": False} for t in tags]
        + [{"name": t, "rank": 60, "isMediaSpoiler": True} for t in spoiler_tags],
    }


def catalogue(count: int, *, start: int = 1000, country: str = "KR", **fixed: Any) -> list[dict]:
    """``count`` varied series, ids ``start..``: a rotation of genres, tags,
    statuses and popularity, so filters have something to remove."""
    genre_sets = [
        ("Action", "Fantasy"), ("Romance", "Drama"), ("Comedy", "Slice of Life"),
        ("Horror", "Psychological"), ("Action", "Adventure"), ("Mystery", "Thriller"),
    ]
    tag_sets = [("Reincarnation",), ("Martial Arts",), ("School",), ("Revenge",), ("Isekai",), ()]
    out = []
    for i in range(count):
        args: dict[str, Any] = dict(
            genres=genre_sets[i % len(genre_sets)],
            tags=tag_sets[i % len(tag_sets)],
            country=country,
            status=("RELEASING", "FINISHED")[i % 2],
            chapters=20 + (i * 37) % 400,
            score=60 + (i * 7) % 35,
            popularity=500 + (i * 997) % 60000,
            year=2005 + (i * 3) % 21,
        )
        args.update(fixed)
        out.append(media(start + i, **args))
    return out


class FakeAniList:
    """Search by title, recommendations by id, and listings over ``items``."""

    def __init__(self) -> None:
        self.items: list[dict[str, Any]] = []
        self.search: dict[str, dict[str, Any]] = {}
        self.recs: dict[int, list[tuple[int, dict[str, Any]]]] = {}
        self.down = False
        self.calls = 0
        #: ``(variables, query)`` of every listing request.
        self.listings: list[tuple[dict[str, Any], str]] = []
        self.recs_asked: list[int] = []

    # the catalogue as the listing sees it ----------------------------------

    def _listing(self, variables: dict[str, Any], query: str) -> list[dict[str, Any]]:
        variables = dict(variables)
        if "v" in variables:  # the genre grid's own query: Korean, one genre or tag
            facet = "genre" if "genre_in" in query else "tag"
            variables[facet] = variables["v"]
            variables.setdefault("formats", ["MANGA", "ONE_SHOT"])
            variables.setdefault("country", "KR")
        out = list(self.items)
        if variables.get("country"):
            out = [m for m in out if m["countryOfOrigin"] == variables["country"]]
        out = [m for m in out if m["format"] in variables["formats"]]
        if variables.get("genre"):
            out = [m for m in out if set(variables["genre"]) <= set(m["genres"])]
        if variables.get("tag"):
            out = [
                m for m in out
                if set(variables["tag"]) <= {t["name"] for t in m["tags"] if t["rank"] >= 50}
            ]
        if variables.get("adult") is False:
            out = [m for m in out if not m["isAdult"]]
        if variables.get("status"):
            out = [m for m in out if m["status"] in variables["status"]]
        if "minscore" in variables:
            out = [m for m in out if (m["averageScore"] or 0) > variables["minscore"]]
        if "popmax" in variables:
            out = [m for m in out if (m["popularity"] or 0) < variables["popmax"]]
        if "after" in variables:
            out = [m for m in out if (m["startDate"]["year"] or 0) * 10000 > variables["after"]]
        if "before" in variables:
            out = [m for m in out if (m["startDate"]["year"] or 0) * 10000 < variables["before"]]
        sort = re.search(r"sort:\[?(\w+)", query).group(1)
        key = {
            "POPULARITY_DESC": lambda m: (-(m["popularity"] or 0), -m["id"]),
            "TRENDING_DESC": lambda m: (-(m["popularity"] or 0), -m["id"]),
            "SCORE_DESC": lambda m: (-(m["averageScore"] or 0), -m["id"]),
            "START_DATE_DESC": lambda m: (-(m["startDate"]["year"] or 0), -m["id"]),
        }[sort]
        out.sort(key=key)
        start = (variables["p"] - 1) * PAGE
        return out[start : start + PAGE]

    def handler(self, request: httpx.Request) -> httpx.Response:
        self.calls += 1
        if self.down:
            raise httpx.ConnectError("down", request=request)
        url = str(request.url)
        if not url.startswith(world_recs.ANILIST_URL):
            return httpx.Response(200, json={"results": []})
        body = json.loads(request.content)
        variables, query = body["variables"], body["query"]
        if "s" in variables:
            found = self.search.get(match_key(variables["s"]))
            if found is None:
                return httpx.Response(404, json={"errors": [{"message": "Not Found."}]})
            return httpx.Response(200, json={"data": {"Media": found}})
        if "p" in variables:
            self.listings.append((variables, query))
            return httpx.Response(200, json={"data": {"Page": {"media": self._listing(variables, query)}}})
        if "id" in variables:
            self.recs_asked.append(variables["id"])
            nodes = [
                {"rating": r, "mediaRecommendation": m} for r, m in self.recs.get(variables["id"], [])
            ]
            return httpx.Response(200, json={"data": {"Media": {"recommendations": {"nodes": nodes}}}})
        return httpx.Response(404)


def install(monkeypatch) -> FakeAniList:
    fake = FakeAniList()
    monkeypatch.setattr(world_recs, "_transport", lambda: httpx.MockTransport(fake.handler))
    return fake
