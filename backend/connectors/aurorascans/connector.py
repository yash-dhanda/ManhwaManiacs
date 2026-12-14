"""Aurora Scans online source connector (QiManga / EZManhwa API)."""

from __future__ import annotations

import logging
from concurrent.futures import ThreadPoolExecutor
from typing import Any

from connectors.aurorascans.mappers import (
    API_BASE,
    PAGE_SIZE,
    SITE_BASE,
    chapter_item_to_chapter,
    chapter_pages_to_pages,
    genres_to_browse_modes,
    page_id_chapter_id,
    parse_chapter_id,
    resolve_sort,
    series_detail_to_series,
    series_list_to_paginated,
)
from connectors.base import SourceConnector
from connectors.http.cache import TTLCache
from connectors.http.client import ConnectorHttpError
from connectors.http.ddg_client import DdgSyncHttpClient
from connectors.http.source_tuning import tuning_for
from connectors.models import BrowseMode, Chapter, Page, PaginatedSeriesList, Series

logger = logging.getLogger(__name__)

API_HEADERS = {
    "Accept": "application/json, text/plain, */*",
    "Origin": SITE_BASE,
    "Referer": f"{SITE_BASE}/browse",
}


class AuroraScansConnector(SourceConnector):
    """Browse and read from Aurora Scans (aurorascans.com → qimanga.com)."""

    SOURCE_TYPE = "aurorascans"
    DISPLAY_NAME = "Aurora Scans"
    DESCRIPTION = (
        "Browse and read manhwa and manga from Aurora Scans (QiManga). "
        "Images are proxied through ManhwaManiacs."
    )
    BROWSABLE = True
    SUPPORTS_IMPORT = False

    def __init__(self) -> None:
        # The API advertises 60 requests per 30 s (X-RateLimit-*); the numbers
        # that keep us under it live in connectors/http/source_tuning.py (and
        # MM_AURORASCANS_* env overrides). The client also reads the headers
        # and parks itself when the window is nearly spent.
        tuning = tuning_for(self.SOURCE_TYPE)
        self._http = DdgSyncHttpClient(
            API_BASE,
            headers=API_HEADERS,
            min_interval=tuning.api_min_interval,
            burst=tuning.api_burst,
            max_retries=tuning.max_retries,
        )
        self._series_cache: TTLCache[Series] = TTLCache(ttl_seconds=tuning.chapter_cache_seconds)
        self._chapter_list_cache: TTLCache[list[Chapter]] = TTLCache(
            ttl_seconds=tuning.chapter_cache_seconds
        )
        # Image URLs are static CDN links, so a long TTL is safe, and it keeps
        # a long download from re-asking the (rate-limited) API per page.
        self._page_cache: TTLCache[list[Page]] = TTLCache(ttl_seconds=tuning.page_cache_seconds)
        self._genre_cache: TTLCache[list[BrowseMode]] = TTLCache(ttl_seconds=3600.0)

    @property
    def source_type(self) -> str:
        return self.SOURCE_TYPE

    @property
    def display_name(self) -> str:
        return self.DISPLAY_NAME

    @property
    def description(self) -> str:
        return self.DESCRIPTION

    @property
    def is_browsable(self) -> bool:
        return self.BROWSABLE

    @property
    def supports_import(self) -> bool:
        return self.SUPPORTS_IMPORT

    @property
    def allowed_image_hosts(self) -> frozenset[str]:
        return frozenset({"media.qimanga.com", "media.qimanhwa.com", "qimanga.com"})

    def image_fetch_headers(self) -> dict[str, str]:
        return {"Referer": f"{SITE_BASE}/"}

    def list_browse_modes(self) -> list[BrowseMode]:
        return [
            BrowseMode(id="latest", label="Latest"),
            BrowseMode(id="new", label="New"),
            BrowseMode(id="popular", label="Popular"),
            BrowseMode(id="top_rated", label="Top Rated"),
        ]

    def list_genres(self) -> list[BrowseMode]:
        return self._genre_cache.get_or_set("genres", self._fetch_genres)

    def _fetch_genres(self) -> list[BrowseMode]:
        payload = self._http.get_json("/series/genres")
        return genres_to_browse_modes(payload)

    def _listing_params(
        self,
        page: int,
        *,
        sort: str | None = None,
        query: str | None = None,
        genre: str | None = None,
    ) -> dict[str, Any]:
        params: dict[str, Any] = {
            "page": page,
            "perPage": PAGE_SIZE,
        }
        if query:
            # /series/search rejects the `sort` param with a 400; only the
            # browse endpoint (/series) accepts it.
            params["q"] = query
        else:
            params["sort"] = resolve_sort(sort)
        if genre:
            params["genre"] = genre.strip().lower().replace(" ", "-")
        return params

    def _fetch_listing(
        self,
        page: int,
        *,
        sort: str | None = None,
        query: str | None = None,
        genre: str | None = None,
    ) -> PaginatedSeriesList:
        if page < 1:
            page = 1
        path = "/series/search" if query else "/series"
        payload = self._http.get_json(
            path,
            params=self._listing_params(page, sort=sort, query=query, genre=genre),
        )
        if not isinstance(payload, dict):
            raise ConnectorHttpError("Expected JSON object response.")
        return series_list_to_paginated(payload, page=page)

    def get_series_list(self, page: int, *, sort: str | None = None) -> PaginatedSeriesList:
        listing = self._fetch_listing(page, sort=sort)
        logger.info(
            "Aurora Scans browse sort=%r page=%d count=%d has_more=%s",
            sort,
            page,
            len(listing.items),
            listing.has_more,
        )
        return listing

    def browse_by_genre(
        self,
        genre: str,
        page: int,
        *,
        sort: str | None = None,
    ) -> PaginatedSeriesList:
        return self._fetch_listing(page, sort=sort, genre=genre)

    def search_series(self, query: str, page: int, *, sort: str | None = None) -> PaginatedSeriesList:
        if page < 1:
            page = 1
        normalized = query.strip()
        if not normalized:
            return self.get_series_list(page, sort=sort)
        listing = self._fetch_listing(page, sort=sort, query=normalized)
        logger.info(
            "Aurora Scans search page=%d count=%d sort=%r query=%r",
            page,
            len(listing.items),
            sort,
            normalized,
        )
        return listing

    def _normalize_series_slug(self, series_id: str) -> str:
        return series_id.strip().strip("/").split("/", 1)[0]

    def get_series(self, series_id: str) -> Series | None:
        slug = self._normalize_series_slug(series_id)
        cached = self._series_cache.get(slug)
        if cached is not None:
            return cached
        try:
            payload = self._http.get_json(f"/series/{slug}")
        except ConnectorHttpError:
            return None
        if not isinstance(payload, dict):
            return None
        series = series_detail_to_series(payload)
        if series is None:
            return None
        self._series_cache.set(slug, series)
        return series

    def get_chapters(self, series_id: str) -> list[Chapter]:
        slug = self._normalize_series_slug(series_id)
        return self._chapter_list_cache.get_or_fetch(slug, lambda: self._fetch_chapters(slug))

    def _fetch_chapter_list_page(self, series_slug: str, page: int) -> dict[str, Any] | None:
        try:
            payload = self._http.get_json(
                f"/series/{series_slug}/chapters",
                params={"page": page, "perPage": 100, "sort": "desc"},
            )
        except ConnectorHttpError:
            return None
        return payload if isinstance(payload, dict) else None

    def _fetch_chapters(self, series_slug: str) -> list[Chapter]:
        chapters: list[Chapter] = []

        def absorb(payload: dict[str, Any]) -> None:
            for entry in payload.get("data") or []:
                if isinstance(entry, dict):
                    chapter = chapter_item_to_chapter(entry, series_slug=series_slug)
                    if chapter is not None:
                        chapters.append(chapter)

        first = self._fetch_chapter_list_page(series_slug, 1)
        if first is None:
            return []
        if first is not None:
            absorb(first)
            total_pages = int(first.get("totalPages") or 1)
            # Pages 2..N used to be fetched one after another (a 500-chapter
            # series is 5 round trips in a row). Once page 1 has said how many
            # there are, the rest are independent; the client's token bucket
            # and rate-limit cooldown still bound how fast they go out.
            if total_pages > 1:
                rest = range(2, total_pages + 1)
                with ThreadPoolExecutor(max_workers=min(4, len(rest))) as pool:
                    payloads = list(
                        pool.map(
                            lambda number: self._fetch_chapter_list_page(series_slug, number),
                            rest,
                        )
                    )
                # One failed page means a list with a hole in it. Return
                # nothing (get_or_fetch does not cache an empty list) rather
                # than hand the reader a truncated chapter list.
                if any(payload is None for payload in payloads):
                    logger.warning(
                        "Aurora Scans chapter list for %r incomplete; discarding", series_slug
                    )
                    return []
                for payload in payloads:
                    absorb(payload)
        # API returns chapters newest-first (sort=desc); the reader and
        # prev/next navigation (BrowseService.get_reader_chapter) require
        # ascending order, so normalize before returning.
        chapters.sort(key=lambda chapter: chapter.number if chapter.number is not None else 0.0)
        return chapters

    def get_chapter_pages(self, chapter_id: str) -> list[Page]:
        # Single flight, and a failed fetch (``[]``) is NOT cached: it used to
        # be, so one 429 on the manifest call pinned "no pages" for the whole
        # TTL and the queue's retry was served the same failure.
        return self._page_cache.get_or_fetch(
            chapter_id, lambda: self._fetch_chapter_pages(chapter_id)
        )

    def _fetch_chapter_pages(self, chapter_id: str) -> list[Page]:
        parsed = parse_chapter_id(chapter_id)
        if parsed is None:
            return []
        series_slug, chapter_slug = parsed
        try:
            payload = self._http.get_json(f"/series/{series_slug}/chapters/{chapter_slug}")
        except ConnectorHttpError:
            return []
        if not isinstance(payload, dict):
            return []
        pages = chapter_pages_to_pages(chapter_id, payload)
        if pages:
            return pages
        return []

    def find_page(self, page_id: str) -> Page | None:
        chapter_id = page_id_chapter_id(page_id)
        if chapter_id is None:
            return None
        for page in self.get_chapter_pages(chapter_id):
            if page.id == page_id:
                return page
        return None
