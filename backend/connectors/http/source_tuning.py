"""One place for the per-source speed and politeness numbers.

Everything that decides how hard we lean on a source's own servers lives in
``_DEFAULTS`` below, so "make it faster" or "back off" is a one-line change.
Each number can also be overridden without a deploy of code, from the
environment (``MM_<SOURCE>_<SETTING>``, e.g. ``MM_ASURASCANS_API_MIN_INTERVAL``):

==========================  ==================================================
``API_MIN_INTERVAL``        seconds between API requests, long-run average
``API_BURST``               how many API requests may leave back to back
``MAX_RETRIES``             attempts per API request (429/5xx backoff inside)
``PAGE_CACHE_SECONDS``      how long a chapter's page-URL list is reused
``CHAPTER_CACHE_SECONDS``   how long a series' chapter list is reused
==========================  ==================================================

What the numbers rest on (measured from the VPS, 2026-12-14):

* **AsuraScans** (``api.asurascans.com``) answers JSON that Cloudflare caches
  (``s-maxage`` 300-3600 s) and advertises no rate limit. Its images come from
  ``cdn.asurascans.com`` with ``max-age=31536000, immutable`` and
  ``cf-cache-status: HIT``. Nothing documents a ceiling, so 10 requests/s is a
  deliberate, still modest, choice -- not a known limit.
* **Aurora Scans** (``api.qimanga.com``) advertises ``X-RateLimit-Limit: 60``
  with a 30 s window (``X-RateLimit-Reset`` counts down from 30). That is a
  REAL ceiling of 2 requests/s on average. 1.5/s sustained plus a burst of 12
  keeps ``burst + rate * 30 s`` = 57, under 60, so a full burst can never
  cross the line inside one window. Its images (``media.qimanga.com``) are
  CDN-cached and not part of that budget.

Raising these is how you trade politeness for speed. The risk of doing so is
the VPS egress IP being throttled or blocked by the source's Cloudflare, which
then affects every user of the box, not just the downloader.
"""

from __future__ import annotations

import os
from dataclasses import dataclass, replace


@dataclass(frozen=True)
class SourceTuning:
    api_min_interval: float
    api_burst: int
    max_retries: int
    page_cache_seconds: float
    chapter_cache_seconds: float


_DEFAULTS: dict[str, SourceTuning] = {
    "asurascans": SourceTuning(
        api_min_interval=0.10,  # 10 req/s long-run (was 0.21 = 4.7/s)
        api_burst=8,
        max_retries=4,
        page_cache_seconds=3600.0,  # was 600; CDN urls are immutable
        chapter_cache_seconds=300.0,
    ),
    "aurorascans": SourceTuning(
        api_min_interval=0.67,  # 1.5 req/s: stays under the advertised 60/30 s
        api_burst=12,
        max_retries=4,
        page_cache_seconds=3600.0,  # was 600; image urls are static
        chapter_cache_seconds=300.0,
    ),
}


def _env_number(name: str, cast):
    raw = os.getenv(name)
    if raw is None or not raw.strip():
        return None
    try:
        return cast(raw.strip())
    except ValueError:
        return None


def tuning_for(source_type: str) -> SourceTuning:
    """The source's tuning with any ``MM_<SOURCE>_*`` overrides applied.

    Read at connector construction, so a changed env var needs a restart --
    the same as every other ``MM_*`` setting. A malformed value is ignored
    rather than crashing the registry at import.
    """
    base = _DEFAULTS[source_type]
    prefix = f"MM_{source_type.upper()}_"
    interval = _env_number(prefix + "API_MIN_INTERVAL", float)
    burst = _env_number(prefix + "API_BURST", int)
    retries = _env_number(prefix + "MAX_RETRIES", int)
    page_ttl = _env_number(prefix + "PAGE_CACHE_SECONDS", float)
    chapter_ttl = _env_number(prefix + "CHAPTER_CACHE_SECONDS", float)
    return replace(
        base,
        api_min_interval=base.api_min_interval if interval is None or interval < 0 else interval,
        api_burst=base.api_burst if burst is None or burst < 1 else burst,
        max_retries=base.max_retries if retries is None or retries < 1 else retries,
        page_cache_seconds=base.page_cache_seconds if page_ttl is None or page_ttl <= 0 else page_ttl,
        chapter_cache_seconds=(
            base.chapter_cache_seconds if chapter_ttl is None or chapter_ttl <= 0 else chapter_ttl
        ),
    )
