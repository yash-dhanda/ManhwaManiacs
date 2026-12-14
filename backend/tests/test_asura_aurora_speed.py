"""Download-speed work for AsuraScans and Aurora Scans.

Pins the parts that make a chapter download faster without leaning harder on
the sites than they advertise: per-source tuning in one place, a token bucket
that cannot cross Aurora's published 60-per-30-seconds window, a shared
cooldown on 429, single-flight page-list fetches and no caching of failures.
"""

from __future__ import annotations

import threading
import time
from types import SimpleNamespace
from unittest.mock import patch

import pytest

from connectors.asurascans.connector import AsuraScansConnector
from connectors.aurorascans.connector import AuroraScansConnector
from connectors.http.cache import TTLCache
from connectors.http.client import ConnectorHttpError
from connectors.http.ddg_client import DdgSyncHttpClient
from connectors.http.pacing import (
    MAX_COOLDOWN_SECONDS,
    Cooldown,
    retry_after_seconds,
    window_exhausted_wait,
)
from connectors.http.source_tuning import tuning_for


# --- tuning -----------------------------------------------------------------


def test_aurora_default_budget_stays_inside_the_advertised_window() -> None:
    """burst + rate * window must stay under 60 requests per 30 s."""
    tuning = tuning_for("aurorascans")
    worst_case = tuning.api_burst + (30.0 / tuning.api_min_interval)
    assert worst_case <= 60, worst_case


def test_asura_is_faster_than_the_old_default() -> None:
    tuning = tuning_for("asurascans")
    assert tuning.api_min_interval < 0.21
    assert tuning.api_burst > 1
    assert tuning.page_cache_seconds > 600


def test_env_overrides_apply_and_bad_values_are_ignored(monkeypatch) -> None:
    monkeypatch.setenv("MM_ASURASCANS_API_MIN_INTERVAL", "0.5")
    monkeypatch.setenv("MM_ASURASCANS_API_BURST", "not-a-number")
    monkeypatch.setenv("MM_ASURASCANS_PAGE_CACHE_SECONDS", "  ")
    tuning = tuning_for("asurascans")
    assert tuning.api_min_interval == 0.5
    assert tuning.api_burst == 8  # default kept
    assert tuning.page_cache_seconds == 3600.0


def test_connectors_use_their_tuning() -> None:
    asura = AsuraScansConnector()
    aurora = AuroraScansConnector()
    try:
        assert asura._http._min_interval == tuning_for("asurascans").api_min_interval
        assert asura._http._burst == tuning_for("asurascans").api_burst
        assert aurora._http._min_interval == tuning_for("aurorascans").api_min_interval
        assert aurora._http._burst == tuning_for("aurorascans").api_burst
    finally:
        asura._http.close()
        aurora._http.close()


# --- pacing -----------------------------------------------------------------


def test_window_exhausted_wait_reads_ratelimit_headers() -> None:
    assert window_exhausted_wait({"X-RateLimit-Remaining": "40", "X-RateLimit-Reset": "20"}) == 0.0
    assert window_exhausted_wait({"x-ratelimit-remaining": "1", "x-ratelimit-reset": "12"}) == 12.0
    assert window_exhausted_wait({"x-ratelimit-remaining": "0", "x-ratelimit-reset": "9999"}) == MAX_COOLDOWN_SECONDS
    assert window_exhausted_wait({}) == 0.0
    assert window_exhausted_wait({"x-ratelimit-remaining": "x", "x-ratelimit-reset": "y"}) == 0.0


def test_retry_after_prefers_retry_after_then_reset() -> None:
    assert retry_after_seconds({"retry-after": "3", "x-ratelimit-reset": "30"}) == 3.0
    assert retry_after_seconds({"x-ratelimit-reset": "30"}) == 30.0
    assert retry_after_seconds({}) is None


def test_cooldown_blocks_every_waiter() -> None:
    cooldown = Cooldown()
    cooldown.start(0.2)
    started = time.monotonic()
    done: list[float] = []

    def waiter() -> None:
        cooldown.wait()
        done.append(time.monotonic() - started)

    threads = [threading.Thread(target=waiter) for _ in range(4)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    assert len(done) == 4 and min(done) >= 0.15, done


def test_cooldown_never_shortens_and_is_clamped() -> None:
    cooldown = Cooldown()
    cooldown.start(10_000)
    assert cooldown.remaining() <= MAX_COOLDOWN_SECONDS
    before = cooldown.remaining()
    cooldown.start(0.01)
    assert cooldown.remaining() >= before - 0.5


class _FakeResponse:
    def __init__(self, status: int, body: str = "{}", headers: dict | None = None) -> None:
        self.status_code = status
        self.reason = "x"
        self.text = body
        self.headers = headers or {}


def _ddg(**kwargs) -> DdgSyncHttpClient:
    client = DdgSyncHttpClient("https://example.test", **kwargs)
    return client


def test_ddg_client_burst_goes_out_together_then_refills() -> None:
    client = _ddg(min_interval=0.2, burst=5)
    try:
        started = time.monotonic()
        for _ in range(5):
            client._rate_limit()
        assert time.monotonic() - started < 0.1
        client._rate_limit()  # sixth must wait for a refill
        assert time.monotonic() - started >= 0.15
    finally:
        client.close()


def test_ddg_client_default_is_still_serial() -> None:
    client = _ddg(min_interval=0.05)
    try:
        started = time.monotonic()
        for _ in range(4):
            client._rate_limit()
        assert time.monotonic() - started >= 0.14
    finally:
        client.close()


def test_ddg_429_parks_the_whole_client_and_retries(monkeypatch) -> None:
    client = _ddg(min_interval=0.0, max_retries=3)
    responses = [
        _FakeResponse(429, headers={"Retry-After": "1"}),
        _FakeResponse(200, '{"ok": true}'),
    ]
    calls: list[float] = []

    def fake_send(*args, **kwargs):  # noqa: ANN002, ANN003
        calls.append(time.monotonic())
        return responses.pop(0)

    monkeypatch.setattr("connectors.http.ddg_client.send_with_redirect_validation", fake_send)
    try:
        assert client.get_json("/x") == {"ok": True}
    finally:
        client.close()
    assert len(calls) == 2
    assert calls[1] - calls[0] >= 0.9  # waited out the cooldown, not 0.5 s


def test_ddg_nearly_spent_window_pauses_before_the_next_request(monkeypatch) -> None:
    client = _ddg(min_interval=0.0)
    seen = {}

    def fake_send(*args, **kwargs):  # noqa: ANN002, ANN003
        return _FakeResponse(
            200, "{}", {"x-ratelimit-remaining": "1", "x-ratelimit-reset": "1"}
        )

    monkeypatch.setattr("connectors.http.ddg_client.send_with_redirect_validation", fake_send)
    try:
        client.get_json("/x")
        seen["remaining"] = client._cooldown.remaining()
    finally:
        client.close()
    assert 0.5 <= seen["remaining"] <= 1.0


def test_ddg_does_not_retry_a_404(monkeypatch) -> None:
    client = _ddg(min_interval=0.0, max_retries=3)
    calls = []

    def fake_send(*args, **kwargs):  # noqa: ANN002, ANN003
        calls.append(1)
        return _FakeResponse(404)

    monkeypatch.setattr("connectors.http.ddg_client.send_with_redirect_validation", fake_send)
    try:
        with pytest.raises(ConnectorHttpError):
            client.get_json("/gone")
    finally:
        client.close()
    assert len(calls) == 1


# --- caches -----------------------------------------------------------------


def test_get_or_fetch_is_single_flight() -> None:
    cache: TTLCache[list[int]] = TTLCache(ttl_seconds=60)
    calls = []

    def slow() -> list[int]:
        calls.append(1)
        time.sleep(0.1)
        return [1, 2, 3]

    results: list[list[int]] = []
    threads = [
        threading.Thread(target=lambda: results.append(cache.get_or_fetch("k", slow)))
        for _ in range(6)
    ]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    assert len(calls) == 1
    assert results == [[1, 2, 3]] * 6


def test_get_or_fetch_does_not_cache_an_empty_result() -> None:
    cache: TTLCache[list[int]] = TTLCache(ttl_seconds=60)
    answers = iter([[], [7]])
    assert cache.get_or_fetch("k", lambda: next(answers)) == []
    assert cache.get_or_fetch("k", lambda: next(answers)) == [7]
    assert cache.get_or_fetch("k", lambda: pytest.fail("cached now")) == [7]


def test_get_or_fetch_forgets_its_lock_when_the_factory_raises() -> None:
    cache: TTLCache[list[int]] = TTLCache(ttl_seconds=60)

    def boom() -> list[int]:
        raise RuntimeError("upstream down")

    with pytest.raises(RuntimeError):
        cache.get_or_fetch("k", boom)
    assert cache._flights == {}


# --- connectors -------------------------------------------------------------

ASURA_CHAPTER = "demo-series-1234abcd/chapters/1"


def _asura_payload() -> dict:
    return {"data": {"chapter": {"pages": [{"url": "https://cdn.asurascans.com/a.webp"}]}}}


def test_asura_page_list_is_fetched_once_for_concurrent_images() -> None:
    connector = AsuraScansConnector()
    calls = []

    def fake_get_json(path, params=None):  # noqa: ANN001
        calls.append(path)
        time.sleep(0.05)
        return _asura_payload()

    try:
        with patch.object(connector._http, "get_json", side_effect=fake_get_json):
            with patch(
                "connectors.asurascans.connector.parse_chapter_id",
                return_value=("demo", "1"),
            ):
                threads = [
                    threading.Thread(target=connector.get_chapter_pages, args=(ASURA_CHAPTER,))
                    for _ in range(5)
                ]
                for thread in threads:
                    thread.start()
                for thread in threads:
                    thread.join()
    finally:
        connector._http.close()
    assert len(calls) == 1


def test_aurora_failed_page_fetch_is_not_cached() -> None:
    connector = AuroraScansConnector()
    chapter_id = "demo-series/chapters/chapter-1"
    good = {"images": [{"url": "https://media.qimanga.com/1.webp", "order": 0}]}
    answers = [ConnectorHttpError("429", status_code=429), good]

    def fake_get_json(path, params=None):  # noqa: ANN001
        answer = answers.pop(0)
        if isinstance(answer, Exception):
            raise answer
        return answer

    try:
        with patch.object(connector._http, "get_json", side_effect=fake_get_json):
            # The release branch raises for a non-404 failure (BrowseService maps
            # it to a 502), where the reference commit returned []. Either way
            # nothing is cached and the retry must refetch.
            with pytest.raises(ConnectorHttpError):
                connector.get_chapter_pages(chapter_id)
            pages = connector.get_chapter_pages(chapter_id)  # the retry must refetch
    finally:
        connector._http.close()
    assert len(pages) == 1


def test_aurora_fetches_remaining_chapter_list_pages_in_parallel() -> None:
    connector = AuroraScansConnector()
    active = 0
    peak = 0
    lock = threading.Lock()

    def entry(n: int) -> dict:
        return {"slug": f"chapter-{n}", "number": n}

    def fake_get_json(path, params=None):  # noqa: ANN001
        nonlocal active, peak
        page = params["page"]
        with lock:
            active += 1
            peak = max(peak, active)
        time.sleep(0.05)
        with lock:
            active -= 1
        return {"totalPages": 4, "data": [entry(page)]}

    try:
        with patch.object(connector._http, "get_json", side_effect=fake_get_json):
            chapters = connector.get_chapters("demo-series")
    finally:
        connector._http.close()
    assert [c.number for c in chapters] == [1.0, 2.0, 3.0, 4.0]
    assert peak > 1


def test_asura_series_detail_and_chapters_overlap() -> None:
    connector = AsuraScansConnector()
    active = 0
    peak = 0
    lock = threading.Lock()

    def fake_get_json(path, params=None):  # noqa: ANN001
        nonlocal active, peak
        with lock:
            active += 1
            peak = max(peak, active)
        time.sleep(0.05)
        with lock:
            active -= 1
        if path.endswith("/chapters"):
            return {"data": [{"number": 1, "slug": "chapter-1"}]}
        return {"series": {"slug": "demo-1234abcd", "title": "Demo"}}

    try:
        with patch.object(connector._http, "get_json", side_effect=fake_get_json):
            series = connector.get_series("demo-1234abcd")
    finally:
        connector._http.close()
    assert series is not None and series.chapter_count == 1
    assert peak == 2


# --- rate limit key ---------------------------------------------------------


def test_page_image_bucket_is_keyed_per_source() -> None:
    from core.rate_limit import page_image_key

    def request(source: str):
        return SimpleNamespace(
            headers={"cf-connecting-ip": "203.0.113.9"},
            client=None,
            path_params={"source_id": source},
        )

    assert page_image_key(request("asurascans")) != page_image_key(request("aurorascans"))
    assert page_image_key(request("asurascans")) == page_image_key(request("asurascans"))
