"""Render the covers of every source's front pages before anyone asks.

A phone that opens a source for the first time used to wait for the listing,
then for each cover to be fetched upstream and resized. Doing that here, on a
timer, means the grid is a cache read. ``GET /sources/covers`` hands clients
the resulting list so they can keep the same covers on the device.

Cheap after the first pass: a rendered cover stays valid for
``cover_cache_ttl_minutes`` (30 days), so later passes only fetch new titles.
"""

from __future__ import annotations

import logging
import threading
import time
from concurrent.futures import ThreadPoolExecutor

from connectors.registry import list_installed_connectors
from database.session import SessionLocal
from services.browse_service import BrowseService
from services.source_cache_service import SourceCacheService

logger = logging.getLogger(__name__)

#: The listings warmed for each source: the default one, and "popular" where
#: the source has it. First page only; this is not a catalogue crawl.
WARM_SORTS: tuple[str | None, ...] = (None, "popular")
#: What an iPhone or a dense Android asks for in a three-column grid, and 9 in
#: 10 of the rows production held (3,227 of 3,637).
WARM_WIDTH = 480
WARM_FORMAT = "webp"
#: Sources at a time. Each one works through its own covers in order, so no
#: site sees more than one request at once from here. 4 vCPU, shared.
WORKERS = 4
INTERVAL_SECONDS = 6 * 60 * 60
#: Long enough after boot that a deploy's health check and first readers win.
START_DELAY_SECONDS = 90


def _warm_source(source_id: str, stop: threading.Event) -> int:
    """Warm one source; returns how many covers are ready. Never raises."""
    ready = 0
    with SessionLocal() as db:
        # Rows are global and gated on every read, so warm with the gate open.
        browse = BrowseService(mature_enabled=True, db=db)
        cache = SourceCacheService(db, browse)
        advertised = {mode["id"] for mode in browse.list_browse_modes(source_id)}
        for sort in WARM_SORTS:
            if sort is not None and sort not in advertised:
                continue
            try:
                listing = cache.get_browse_page(source_id, sort=sort)
            except Exception as exc:  # noqa: BLE001 - one bad source must not end the pass
                logger.info("cover warm: %s did not list (%s)", source_id, exc)
                return ready
            failures = 0
            for item in listing.get("items") or []:
                if stop.is_set():
                    return ready
                try:
                    cache.get_series_cover(
                        source_id, str(item["id"]), width=WARM_WIDTH, fmt=WARM_FORMAT
                    )
                    ready += 1
                    failures = 0
                except Exception:  # noqa: BLE001
                    db.rollback()
                    failures += 1
                    # A source refusing its images refuses all of them.
                    if failures >= 4:
                        logger.info("cover warm: %s refuses its covers", source_id)
                        return ready
    return ready


def warm_covers(stop: threading.Event | None = None) -> int:
    """One pass over every browsable source."""
    stop = stop or threading.Event()
    started = time.monotonic()
    sources = [
        d.source_type
        for d in list_installed_connectors(browsable_only=True, include_mature=True)
    ]

    def one(source_id: str) -> int:
        if stop.is_set():
            return 0
        try:
            return _warm_source(source_id, stop)
        except Exception:  # noqa: BLE001
            logger.exception("cover warm failed for %s", source_id)
            return 0

    with ThreadPoolExecutor(WORKERS, thread_name_prefix="cover-warm") as pool:
        total = sum(pool.map(one, sources))
    logger.info(
        "cover warm: %d covers ready across %d sources in %.0fs",
        total, len(sources), time.monotonic() - started,
    )
    return total


class CoverWarmer:
    """Runs ``warm_covers`` shortly after boot and every six hours."""

    def __init__(self) -> None:
        self._stop = threading.Event()
        self._thread: threading.Thread | None = None

    def start(self) -> None:
        if self._thread is not None:
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._loop, name="cover-warmer", daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._stop.set()
        if self._thread is not None:
            self._thread.join(timeout=2.0)
            self._thread = None

    def _loop(self) -> None:
        delay = START_DELAY_SECONDS
        while not self._stop.wait(delay):
            delay = INTERVAL_SECONDS
            try:
                warm_covers(self._stop)
            except Exception:  # noqa: BLE001 - the next pass tries again
                logger.exception("cover warm pass failed")
