"""AsuraScans online source connector."""

from __future__ import annotations

import logging
import threading
from concurrent.futures import ThreadPoolExecutor
from typing import Any
from connectors.ids import fully_unquote

from connectors.asurascans.mappers import (
    API_BASE,
    PAGE_SIZE,
    chapter_identity as _chapter_identity,
    chapter_item_to_chapter,
    chapter_pages_lock,
    chapter_pages_to_pages,
    page_id_chapter_id,
    parse_chapter_id,
    series_detail_to_series,
    series_id_to_api_key,
    series_identity as _series_identity,
    series_item_to_series,
    series_list_to_paginated,
)
from connectors.base import ChapterLockedError, SourceConnector
from connectors.http.cache import TTLCache
from connectors.http.cf_client import CfSyncHttpClient
from connectors.http.client import ConnectorHttpError, SyncConnectorHttpClient
from connectors.http.source_tuning import tuning_for
from connectors.models import BrowseMode, Chapter, Page, PaginatedSeriesList, Series

logger = logging.getLogger(__name__)

# Canonical ``new`` (most recently added series). The API's only real orderings
# are ``popular`` and ``latest`` (pinned first, then newest chapter); any other
# value falls back to creation order, which is what the legacy ``updated`` id
# has always requested. ``updated``/``trending`` stay accepted as-is.
_API_SORT = {"new": "updated"}


IMAGE_BASE = "https://cdn.asurascans.com"


class AsuraScansConnector(SourceConnector):
    """Browse and read manhwa/manhua from AsuraScans."""

    SOURCE_TYPE = "asurascans"
    DISPLAY_NAME = "AsuraScans"
    DESCRIPTION = (
        "Browse and read manhwa and manhua from AsuraScans. "
        "Images are proxied through ManhwaManiacs for reliable local reading."
    )
    BROWSABLE = True
    SUPPORTS_IMPORT = False

    def __init__(self) -> None:
        # Speed/politeness numbers live in connectors/http/source_tuning.py
        # (and MM_ASURASCANS_* env overrides), not here.
        tuning = tuning_for(self.SOURCE_TYPE)
        self._http = SyncConnectorHttpClient(
            API_BASE,
            min_interval=tuning.api_min_interval,
            burst=tuning.api_burst,
            max_retries=tuning.max_retries,
        )
        # One browser-fingerprint client per worker thread: a curl_cffi session
        # is not safe to share, and the image proxy runs on a threadpool.
        self._image_local = threading.local()
        self._series_cache: TTLCache[Series] = TTLCache(ttl_seconds=tuning.chapter_cache_seconds)
        self._chapter_list_cache: TTLCache[list[Chapter]] = TTLCache(
            ttl_seconds=tuning.chapter_cache_seconds
        )
        # Page URLs are immutable CDN links (``max-age=31536000, immutable``),
        # so a long TTL is safe -- and it matters: a big download fetches
        # images for many minutes after its manifest, and every expiry meant
        # one more manifest call per page proxied.
        self._page_cache: TTLCache[list[Page]] = TTLCache(ttl_seconds=tuning.page_cache_seconds)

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
        return frozenset({"asurascans.com", "asuracomic.net"})

    def fetch_proxied_image(self, url: str) -> tuple[str, bytes] | None:
        """Fetch page images and covers with a browser TLS fingerprint.

        cdn.asurascans.com started answering a plain client with a Cloudflare
        "Just a moment..." 403, so every page of every chapter came back as a
        502 from the image proxy and the reader said the page did not load.
        The same request through curl_cffi's Chrome impersonation gets the
        image.
        """
        client = getattr(self._image_local, "client", None)
        if client is None:
            # min_interval=0: this is a CDN, not the site; spacing image bytes
            # 0.21 s apart capped every download at about 5 pages a second.
            client = CfSyncHttpClient(IMAGE_BASE, min_interval=0.0)
            self._image_local.client = client
        return client.get_bytes(url)

    def _log_request(
        self,
        operation: str,
        path: str,
        *,
        params: dict[str, Any] | None = None,
        status: str,
        parsed_id: str | None = None,
        detail: str | None = None,
    ) -> None:
        message = (
            f"AsuraScans {operation} {API_BASE}{path} "
            f"params={params or {}} status={status}"
        )
        if parsed_id is not None:
            message += f" parsed_id={parsed_id}"
        if detail:
            message += f" detail={detail}"
        logger.info(message)

    #: Ids advertised before the canonical popular/latest/new set. ``new`` sends the API's ``updated`` ordering, which is what the old id sent.
    LEGACY_SORT_ALIASES = {"updated": "new"}

    def list_browse_modes(self) -> list[BrowseMode]:
        return [
            BrowseMode(id="default", label="All"),
            BrowseMode(id="popular", label="Popular"),
            BrowseMode(id="latest", label="Latest"),
            BrowseMode(id="new", label="New"),
            BrowseMode(id="trending", label="Trending"),
            BrowseMode(id="rating", label="Top Rated"),
        ]

    def _series_params(
        self,
        *,
        page: int,
        search: str | None = None,
        sort: str | None = None,
    ) -> dict[str, Any]:
        # AsuraScans ignores `page`; pagination uses offset/limit.
        safe_page = max(page, 1)
        params: dict[str, Any] = {
            "limit": PAGE_SIZE,
            "offset": (safe_page - 1) * PAGE_SIZE,
        }
        if search:
            params["search"] = search
        if sort and sort != "default":
            params["sort"] = _API_SORT.get(sort, sort)
        return params

    def _normalize_series_id(self, series_id: str) -> str:
        return series_id_to_api_key(fully_unquote(series_id))

    # Asura rotates the suffix on every slug (see ``mappers._SLUG_SUFFIX``),
    # and the old slug keeps resolving. So one series reaches readers under
    # several keys, and a follow made under last week's key must still be
    # recognised from this week's. Keys stay what they are -- rows already
    # stored under old suffixes keep working, and are still fetched with --
    # and only the question "same series?" goes through these.

    def series_identity(self, series_key: str) -> str:
        return _series_identity(fully_unquote(series_key))

    def chapter_identity(self, chapter_key: str) -> str:
        return _chapter_identity(fully_unquote(chapter_key))

    def get_series_list(self, page: int, *, sort: str | None = None) -> PaginatedSeriesList:
        if page < 1:
            page = 1
        path = "/api/series"
        params = self._series_params(page=page, sort=sort)
        try:
            payload = self._http.get_json(path, params=params)
        except ConnectorHttpError as exc:
            self._log_request("browse", path, params=params, status="error", detail=str(exc))
            raise
        listing = series_list_to_paginated(payload, page=page, page_size=PAGE_SIZE)
        sample_id = listing.items[0].id if listing.items else None
        self._log_request(
            "browse",
            path,
            params=params,
            status="ok",
            parsed_id=sample_id,
            detail=(
                f"page={page} count={len(listing.items)} total={listing.total} "
                f"has_more={listing.has_more}"
            ),
        )
        return listing

    def search_series(self, query: str, page: int, *, sort: str | None = None) -> PaginatedSeriesList:
        if page < 1:
            page = 1
        normalized = query.strip()
        if not normalized:
            return self.get_series_list(page, sort=sort)
        path = "/api/series"
        params = self._series_params(page=page, search=normalized, sort=sort)
        try:
            payload = self._http.get_json(path, params=params)
        except ConnectorHttpError as exc:
            self._log_request("search", path, params=params, status="error", detail=str(exc))
            raise
        listing = series_list_to_paginated(payload, page=page, page_size=PAGE_SIZE)
        sample_id = listing.items[0].id if listing.items else None
        self._log_request(
            "search",
            path,
            params=params,
            status="ok",
            parsed_id=sample_id,
            detail=(
                f"page={page} count={len(listing.items)} total={listing.total} "
                f"has_more={listing.has_more} query={normalized!r}"
            ),
        )
        return listing

    def get_series(self, series_id: str) -> Series | None:
        api_key = self._normalize_series_id(series_id)
        cached = self._series_cache.get(api_key)
        if cached is not None:
            return cached

        path = f"/api/series/{api_key}"
        # The detail document and the chapter list are independent requests;
        # they used to run back to back. The pacing token bucket still bounds
        # the combined rate.
        #
        # Not while the source is cooling down after a 429, though: then the
        # detail call goes first and the chapter list only follows a success.
        # And a detail failure returns at once; it never waits for the
        # chapter call to finish retrying.
        pool = ThreadPoolExecutor(max_workers=1)
        try:
            if self._http._cooldown.remaining() > 0:
                chapters_future = None
            else:
                chapters_future = pool.submit(self.get_chapters, api_key)
            try:
                payload = self._http.get_json(path)
            except ConnectorHttpError as exc:
                self._log_request(
                    "detail",
                    path,
                    status="error",
                    parsed_id=api_key,
                    detail=str(exc),
                )
                if chapters_future is not None:
                    chapters_future.cancel()
                return None
            chapters = (
                chapters_future.result()
                if chapters_future is not None
                else self.get_chapters(api_key)
            )
        finally:
            pool.shutdown(wait=False, cancel_futures=True)
        series = series_detail_to_series(payload, chapter_count=len(chapters))
        if series is None:
            self._log_request(
                "detail",
                path,
                status="error",
                parsed_id=api_key,
                detail="missing series object in API response",
            )
            return None

        if series.id != api_key:
            series = Series(
                id=api_key,
                title=series.title,
                chapter_count=series.chapter_count,
                canonical_path=series.canonical_path,
                description=series.description,
                cover_url=series.cover_url,
                author=series.author,
                artist=series.artist,
                status=series.status,
                genres=series.genres,
                latest_chapter=series.latest_chapter,
            )

        self._log_request(
            "detail",
            path,
            status="ok",
            parsed_id=series.id,
            detail=f"chapters={series.chapter_count}",
        )
        self._series_cache.set(api_key, series)
        return series

    def get_chapters(self, series_id: str) -> list[Chapter]:
        api_key = self._normalize_series_id(series_id)
        return self._chapter_list_cache.get_or_fetch(
            api_key, lambda: self._fetch_chapters(api_key)
        )

    def _fetch_chapters(self, series_id: str) -> list[Chapter]:
        path = f"/api/series/{series_id}/chapters"
        try:
            payload = self._http.get_json(path)
        except ConnectorHttpError as exc:
            self._log_request(
                "chapters",
                path,
                status="error",
                parsed_id=series_id,
                detail=str(exc),
            )
            return []

        data = payload.get("data") or []
        chapters = [
            chapter_item_to_chapter(item, series_id=series_id)
            for item in data
            if isinstance(item, dict)
        ]
        chapters.sort(key=lambda chapter: chapter.number if chapter.number is not None else 0)
        self._log_request(
            "chapters",
            path,
            status="ok",
            parsed_id=series_id,
            detail=f"count={len(chapters)}",
        )
        return chapters

    def get_chapter_pages(self, chapter_id: str) -> list[Page]:
        # Single flight: the image proxy asks for the same chapter's page list
        # once per page, several at a time, so a cold cache used to cost one
        # manifest call per concurrent image.
        return self._page_cache.get_or_fetch(
            chapter_id, lambda: self._fetch_chapter_pages(chapter_id)
        )

    def _fetch_chapter_pages(self, chapter_id: str) -> list[Page]:
        parsed = parse_chapter_id(chapter_id)
        if parsed is None:
            self._log_request(
                "pages",
                "/api/series/{series}/chapters/{chapter}",
                status="error",
                parsed_id=chapter_id,
                detail="invalid chapter id format",
            )
            return []

        series_id, chapter_ref = parsed
        path = f"/api/series/{series_id}/chapters/{chapter_ref}"
        try:
            payload = self._http.get_json(path)
        except ConnectorHttpError as exc:
            self._log_request(
                "pages",
                path,
                status="error",
                parsed_id=chapter_id,
                detail=str(exc),
            )
            return []

        locked, locked_until = chapter_pages_lock(payload)
        if locked:
            # Early access: the chapter exists and Asura is serving it to
            # members only. Said as what it is rather than as the empty list
            # below, which every caller reads as "no such chapter". Raised
            # before anything is cached, so the first request after the unlock
            # gets the pages.
            self._log_request(
                "pages",
                path,
                status="locked",
                parsed_id=chapter_id,
                detail=f"until={locked_until}",
            )
            raise ChapterLockedError(locked_until)

        pages = chapter_pages_to_pages(chapter_id, payload)
        self._log_request(
            "pages",
            path,
            status="ok",
            parsed_id=chapter_id,
            detail=f"count={len(pages)}",
        )
        return pages

    def find_page(self, page_id: str) -> Page | None:
        chapter_id = page_id_chapter_id(page_id)
        if chapter_id is None:
            return None
        try:
            pages = self.get_chapter_pages(chapter_id)
        except ChapterLockedError:
            # A page id only exists for a chapter that served pages, so this is
            # a chapter that locked again. To the image route that is a page
            # that is not there.
            return None
        for page in pages:
            if page.id == page_id:
                return page
        return None
