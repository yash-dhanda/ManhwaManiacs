"""TTL cache for connector metadata."""

from __future__ import annotations

import threading
import time
from collections.abc import Callable
from typing import Generic, TypeVar

T = TypeVar("T")

#: Entries one cache keeps before the oldest are dropped. Generous on purpose:
#: the caches hold per-series or per-list-page values, and a bound that bit in
#: ordinary use would turn them into a refetch on every request. It exists so
#: a connector shared for the life of the process cannot grow without limit.
DEFAULT_MAX_ENTRIES = 1024

#: How long a failed ``get_or_fetch`` is remembered (see ``_failures``).
FAILURE_TTL_SECONDS = 5.0


class TTLCache(Generic[T]):
    def __init__(
        self, ttl_seconds: float, max_entries: int | None = DEFAULT_MAX_ENTRIES
    ) -> None:
        self._ttl = ttl_seconds
        self._max_entries = max_entries
        self._entries: dict[str, tuple[float, T]] = {}
        # An expired entry used to leave only when its own key was read again,
        # so keys that are never asked for twice (list pages, retired series)
        # stayed for the life of the process. ``set`` now sweeps them, at most
        # once per TTL, so the cost stays out of the hot path.
        self._next_sweep = time.monotonic() + ttl_seconds
        self._lock = threading.Lock()
        self._flight_guard = threading.Lock()
        self._flights: dict[str, threading.Lock] = {}
        # key -> (expires_at, flight, failed_value, exception). A fetch that
        # failed (empty result, or a raise) is remembered briefly so the
        # threads that were queued on THAT flight's lock return the same
        # failure instead of each re-running the factory one after another. A
        # caller arriving after the flight ended starts a new one (the queue's
        # own retry must really retry); the marker is tied to the flight lock
        # object for exactly that reason. Guarded by ``_lock``.
        self._failures: dict[
            str, tuple[float, threading.Lock, T | None, BaseException | None]
        ] = {}
        self._failure_ttl = FAILURE_TTL_SECONDS

    def get(self, key: str) -> T | None:
        entry = self._entries.get(key)
        if entry is None:
            return None
        expires_at, value = entry
        if time.monotonic() > expires_at:
            # Removed under the lock the sweep and eviction in ``set`` hold, so
            # they never see the dict change under them. Only the entry that
            # was read is dropped: a writer may have replaced it since.
            with self._lock:
                if self._entries.get(key) is entry:
                    del self._entries[key]
            return None
        return value

    def set(self, key: str, value: T) -> None:
        now = time.monotonic()
        with self._lock:
            # Re-inserted rather than overwritten so dict order stays
            # oldest-write-first, which is what eviction below relies on.
            self._entries.pop(key, None)
            self._entries[key] = (now + self._ttl, value)
            self._failures.pop(key, None)
            if now >= self._next_sweep:
                self._next_sweep = now + self._ttl
                for stale in [
                    k for k, (exp, _) in list(self._entries.items()) if now > exp
                ]:
                    self._entries.pop(stale, None)
            if self._max_entries is not None:
                while len(self._entries) > self._max_entries:
                    self._entries.pop(next(iter(self._entries)), None)

    def pop(self, key: str) -> None:
        """Drop a cached entry so the next lookup refetches."""
        with self._lock:
            self._entries.pop(key, None)
            self._failures.pop(key, None)

    def _recent_failure(
        self, key: str, flight: threading.Lock
    ) -> tuple[T | None, BaseException | None] | None:
        with self._lock:
            entry = self._failures.get(key)
            if entry is None:
                return None
            expires_at, failed_flight, value, exc = entry
            if time.monotonic() > expires_at:
                self._failures.pop(key, None)
                return None
            if failed_flight is not flight:
                return None
            return value, exc

    def _remember_failure(
        self,
        key: str,
        flight: threading.Lock,
        value: T | None,
        exc: BaseException | None,
    ) -> None:
        now = time.monotonic()
        with self._lock:
            for stale in [k for k, e in self._failures.items() if now > e[0]]:
                self._failures.pop(stale, None)
            self._failures[key] = (now + self._failure_ttl, flight, value, exc)

    def get_or_set(self, key: str, factory: Callable[[], T]) -> T:
        cached = self.get(key)
        if cached is not None:
            return cached
        value = factory()
        self.set(key, value)
        return value

    def get_or_fetch(
        self,
        key: str,
        factory: Callable[[], T],
        *,
        cache_if: Callable[[T], bool] = bool,
    ) -> T:
        """``get_or_set`` that fetches once per key, and never caches a miss.

        Two problems with ``get_or_set`` for a network-backed value:

        * Single flight. A download opens several page-image requests for one
          chapter at the same moment; on a cold cache every one of them ran its
          own copy of the same upstream manifest call (and spent its own rate
          limit token). Here the first caller fetches and the rest wait on a
          per-key lock, then read the cache.
        * Empty results. A transient failure surfaces as ``[]``/``None``;
          caching that pinned "no pages" for the whole TTL, so the retry the
          queue makes a second later was served the failure again. A value is
          stored only when ``cache_if`` says it is worth keeping (default:
          truthy).
        """
        cached = self.get(key)
        if cached is not None:
            return cached
        with self._flight_guard:
            flight = self._flights.setdefault(key, threading.Lock())
        try:
            with flight:
                cached = self.get(key)
                if cached is not None:
                    return cached
                # The flight we waited on just failed: share its outcome for a
                # few seconds rather than re-running the factory per waiter.
                failure = self._recent_failure(key, flight)
                if failure is not None:
                    failed_value, failed_exc = failure
                    if failed_exc is not None:
                        raise failed_exc
                    return failed_value  # type: ignore[return-value]
                try:
                    value = factory()
                except Exception as exc:
                    self._remember_failure(key, flight, None, exc)
                    raise
                if cache_if(value):
                    self.set(key, value)
                else:
                    self._remember_failure(key, flight, value, None)
                return value
        finally:
            # Dropped only AFTER the value (or failure marker) is stored, so a
            # caller arriving in between cannot create a fresh lock and run a
            # second flight. Also dropped when the factory raises, so the dict
            # cannot grow by one lock per failing key.
            with self._flight_guard:
                if self._flights.get(key) is flight:
                    self._flights.pop(key, None)

    def clear(self) -> None:
        with self._lock:
            self._entries.clear()
            self._failures.clear()
