"""Regression tests for the reviewed defects in the speed-up work."""

from __future__ import annotations

import threading
import time
from types import SimpleNamespace
from unittest.mock import patch

import pytest

import connectors.http.client as http_client
from connectors.asurascans.connector import AsuraScansConnector
from connectors.aurorascans.connector import AuroraScansConnector
from connectors.http.cache import TTLCache
from connectors.http.client import ConnectorHttpError, SyncConnectorHttpClient
from connectors.http.ddg_client import DdgSyncHttpClient
from core.rate_limit import page_image_key


# --- 1. TTLCache.get_or_fetch ------------------------------------------------


def _run_threads(count: int, target) -> list:
    results: list = [None] * count
    barrier = threading.Barrier(count)

    def worker(i: int) -> None:
        barrier.wait()
        try:
            results[i] = ("ok", target())
        except Exception as exc:  # noqa: BLE001
            results[i] = ("err", exc)

    threads = [threading.Thread(target=worker, args=(i,)) for i in range(count)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(10)
    return results


def test_failed_fetch_is_not_rerun_by_every_waiter() -> None:
    cache: TTLCache[list[int]] = TTLCache(60)
    calls = 0

    def factory() -> list[int]:
        nonlocal calls
        calls += 1
        time.sleep(0.1)
        return []

    results = _run_threads(6, lambda: cache.get_or_fetch("k", factory))
    assert calls == 1
    assert all(r == ("ok", []) for r in results)
    # never stored as a real value
    assert cache.get("k") is None


def test_raising_factory_is_shared_by_waiters() -> None:
    cache: TTLCache[list[int]] = TTLCache(60)
    calls = 0

    def factory() -> list[int]:
        nonlocal calls
        calls += 1
        time.sleep(0.1)
        raise RuntimeError("boom")

    results = _run_threads(5, lambda: cache.get_or_fetch("k", factory))
    assert calls == 1
    assert all(kind == "err" and str(exc) == "boom" for kind, exc in results)
    assert cache._flights == {}


def test_later_caller_retries_and_success_clears_the_marker() -> None:
    cache: TTLCache[list[int]] = TTLCache(60)
    attempts = iter([[], [1, 2]])
    assert cache.get_or_fetch("k", lambda: next(attempts)) == []
    # A caller arriving after the failed flight ended is a real retry.
    assert cache.get_or_fetch("k", lambda: next(attempts)) == [1, 2]
    assert cache.get("k") == [1, 2]
    assert "k" not in cache._failures


def test_failure_markers_are_pruned_when_expired() -> None:
    cache: TTLCache[list[int]] = TTLCache(60)
    cache._failure_ttl = 0.02
    cache.get_or_fetch("a", lambda: [])
    time.sleep(0.04)
    cache.get_or_fetch("b", lambda: [])
    assert "a" not in cache._failures


def test_flight_lock_is_dropped_only_after_value_is_set() -> None:
    seen: dict[str, bool] = {}

    class Probe(TTLCache[list[int]]):
        def set(self, key, value):  # noqa: ANN001
            seen["lock_present_at_set"] = key in self._flights
            super().set(key, value)

    cache = Probe(60)
    assert cache.get_or_fetch("k", lambda: [1]) == [1]
    assert seen["lock_present_at_set"] is True
    assert cache._flights == {}


# --- 2. page_image_key -------------------------------------------------------


def _request(source: str, ip: str = "203.0.113.9"):
    return SimpleNamespace(
        headers={"cf-connecting-ip": ip},
        client=None,
        path_params={"source_id": source},
    )


def test_page_image_key_collapses_unknown_sources() -> None:
    keys = {page_image_key(_request(f"made-up-{i}")) for i in range(50)}
    assert keys == {"203.0.113.9|unknown"}
    assert page_image_key(_request("")) == "203.0.113.9|unknown"


def test_page_image_key_normalizes_real_sources() -> None:
    plain = page_image_key(_request("asurascans"))
    assert plain == "203.0.113.9|asurascans"
    for variant in ("AsuraScans", " asurascans ", "asurascans%20", "%61surascans", "%2561surascans"):
        assert page_image_key(_request(variant)) == plain
    assert page_image_key(_request("aurorascans")) != plain
    # per IP still separate
    assert page_image_key(_request("asurascans", ip="198.51.100.1")) != plain


# --- 3. Aurora truncated chapter list ---------------------------------------


def _aurora_payload(page: int) -> dict:
    return {
        "totalPages": 3,
        "data": [{"number": page, "slug": f"chapter-{page}", "title": f"c{page}"}],
    }


def test_aurora_failed_middle_page_raises_and_is_not_cached() -> None:
    connector = AuroraScansConnector()
    state = {"fail_page": 2}

    def fake_get_json(path, params=None):  # noqa: ANN001
        page = params["page"]
        if page == state["fail_page"]:
            raise ConnectorHttpError("boom", status_code=429)
        return _aurora_payload(page)

    try:
        with patch.object(connector._http, "get_json", side_effect=fake_get_json):
            # The release branch raises for a failed page 2+ (a short list must
            # not pass for the whole series); either way nothing is cached.
            with pytest.raises(ConnectorHttpError):
                connector.get_chapters("demo")
            assert connector._chapter_list_cache.get("demo") is None
            state["fail_page"] = 0  # recovered: a full list now comes back
            time.sleep(0)  # (failure marker would only matter inside 5 s)
            connector._chapter_list_cache.pop("demo")
            chapters = connector.get_chapters("demo")
    finally:
        connector._http.close()
    assert [c.number for c in chapters] == [1.0, 2.0, 3.0]
    assert connector._chapter_list_cache.get("demo") is not None


def test_aurora_failed_first_page_returns_empty() -> None:
    connector = AuroraScansConnector()
    try:
        with patch.object(
            connector._http, "get_json", side_effect=ConnectorHttpError("x", status_code=500)
        ):
            assert connector._fetch_chapters("demo") == []
    finally:
        connector._http.close()


# --- 4. rate limiter: drain on cooldown, re-check while waiting ------------


def _clients():
    made = [
        SyncConnectorHttpClient("https://example.test", min_interval=0.05, burst=4),
        DdgSyncHttpClient("https://example.test", min_interval=0.05, burst=4),
    ]
    return made


@pytest.mark.parametrize("index", [0, 1])
def test_cooldown_end_does_not_release_a_full_burst(index: int) -> None:
    client = _clients()[index]
    try:
        client._cooldown.start(0.2)
        start = time.monotonic()
        for _ in range(4):
            client._rate_limit()
        elapsed = time.monotonic() - start
    finally:
        client.close()
    # 0.2 s cooldown, then 3 more gaps of ~0.05 s: with a full burst they
    # would all have gone the instant the cooldown ended (~0.2 s total).
    assert elapsed >= 0.2 + 3 * 0.05 * 0.8, elapsed


@pytest.mark.parametrize("index", [0, 1])
def test_sleeping_thread_does_not_send_into_a_new_cooldown(index: int) -> None:
    client = _clients()[index]
    client._rate_limit()  # burst of 4 ...
    client._rate_limit()
    client._rate_limit()
    client._rate_limit()  # ... now empty; the next caller must sleep
    done: list[float] = []
    started = time.monotonic()

    def waiter() -> None:
        client._rate_limit()
        done.append(time.monotonic() - started)

    thread = threading.Thread(target=waiter)
    try:
        thread.start()
        time.sleep(0.01)  # waiter is now asleep waiting for its token
        client._cooldown.start(0.4)
        thread.join(5)
    finally:
        client.close()
    assert done and done[0] >= 0.39, done


def _response(status: int, headers: dict | None = None):
    return SimpleNamespace(status_code=status, headers=headers or {})


def test_aurora_429_without_headers_escalates_and_resets_on_success() -> None:
    client = DdgSyncHttpClient("https://example.test", min_interval=0.0)
    waits = []
    try:
        for _ in range(5):
            client._cooldown._until = 0.0
            client._note_rate_limit(_response(429))
            waits.append(round(client._cooldown.remaining()))
        assert waits == [5, 10, 20, 30, 30]
        client._note_rate_limit(_response(200))
        client._cooldown._until = 0.0
        client._note_rate_limit(_response(429))
        assert round(client._cooldown.remaining()) == 5
        # a usable Retry-After still wins
        client._cooldown._until = 0.0
        client._note_rate_limit(_response(429, {"Retry-After": "3"}))
        assert round(client._cooldown.remaining()) == 3
    finally:
        client.close()


# --- 5. Asura get_series on detail failure ----------------------------------


def test_asura_detail_failure_does_not_wait_for_chapter_retries() -> None:
    connector = AsuraScansConnector()

    def slow_chapters(series_id):  # noqa: ANN001
        time.sleep(1.5)
        return []

    def failing_detail(path, params=None):  # noqa: ANN001
        raise ConnectorHttpError("nope", status_code=500)

    try:
        with (
            patch.object(connector, "get_chapters", side_effect=slow_chapters),
            patch.object(connector._http, "get_json", side_effect=failing_detail),
        ):
            start = time.monotonic()
            assert connector.get_series("demo-1234abcd") is None
            assert time.monotonic() - start < 0.8
    finally:
        connector._http.close()


def test_asura_no_concurrent_chapter_request_while_cooling_down() -> None:
    connector = AsuraScansConnector()
    order: list[str] = []

    def chapters(series_id):  # noqa: ANN001
        order.append("chapters")
        return []

    def failing_detail(path, params=None):  # noqa: ANN001
        order.append("detail")
        raise ConnectorHttpError("429", status_code=429)

    try:
        connector._http._cooldown.start(5)
        with (
            patch.object(connector, "get_chapters", side_effect=chapters),
            patch.object(connector._http, "get_json", side_effect=failing_detail),
        ):
            assert connector.get_series("demo-1234abcd") is None
    finally:
        connector._http.close()
    assert order == ["detail"]


# --- 6. unused import --------------------------------------------------------


def test_client_does_not_import_unused_window_helper() -> None:
    assert not hasattr(http_client, "window_exhausted_wait")
