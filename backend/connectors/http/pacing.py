"""Shared pacing helpers for source connectors: cooldown and rate-limit headers.

Two things the plain token bucket in the HTTP clients cannot do on its own:

* **A shared cooldown.** When a source answers 429 (or tells us, through its
  ``X-RateLimit-*`` headers, that the window is nearly spent) EVERY thread that
  talks to that source has to stand down, not just the one that saw the
  refusal. Without it, a batch of N workers each retry on their own clock and
  re-trip the limiter together, which is how a short throttle turns into a
  long ban. The cooldown is one timestamp per client; ``wait_for_cooldown``
  is called at the top of every request.
* **Reading what the site says about itself.** Aurora's API (qimanga) sends
  ``X-RateLimit-Limit: 60`` / ``-Remaining`` / ``-Reset`` (seconds to the end
  of a 30 s window) on every response. Honouring them costs nothing and keeps
  the queue under the real limit instead of finding it by being refused.

No evasion lives here: this only slows us down.
"""

from __future__ import annotations

import threading
import time
from collections.abc import Mapping

#: Longest a single cooldown may park the connector. Same reasoning as
#: ``MAX_RETRY_AFTER_SECONDS`` in ``client.py``: the value comes from the
#: origin, and the caller has its own budget.
MAX_COOLDOWN_SECONDS = 30.0

#: When a response says this few requests (or fewer) remain in the window, we
#: pause until the window resets rather than spend the last ones.
RATE_LIMIT_RESERVE = 2


class Cooldown:
    """One "do not send before" timestamp, shared by every thread of a client."""

    def __init__(self) -> None:
        self._until = 0.0
        self._lock = threading.Lock()
        #: Bumped every time a cooldown is started or extended; clients compare
        #: it to know a cooldown happened since they last drained their tokens.
        self.epoch = 0

    def start(self, seconds: float) -> None:
        """Stand down for ``seconds`` (clamped); never shortens an active one."""
        seconds = max(0.0, min(float(seconds), MAX_COOLDOWN_SECONDS))
        if seconds <= 0:
            return
        with self._lock:
            self._until = max(self._until, time.monotonic() + seconds)
            self.epoch += 1

    def remaining(self) -> float:
        with self._lock:
            return max(0.0, self._until - time.monotonic())

    def wait(self) -> None:
        """Block until the cooldown (if any) has passed."""
        while True:
            remaining = self.remaining()
            if remaining <= 0:
                return
            time.sleep(min(remaining, 0.5))


def _header_float(headers: Mapping[str, str], name: str) -> float | None:
    value = headers.get(name)
    if value is None:
        return None
    try:
        return float(str(value).strip())
    except ValueError:
        return None


def retry_after_seconds(headers: Mapping[str, str]) -> float | None:
    """Seconds the origin asked us to wait, from ``Retry-After`` or
    ``X-RateLimit-Reset``; ``None`` when it said nothing usable."""
    for name in ("retry-after", "x-ratelimit-reset"):
        value = _header_float(headers, name)
        if value is not None and value >= 0:
            return value
    return None


def window_exhausted_wait(headers: Mapping[str, str]) -> float:
    """Seconds to pause because the origin says its window is nearly spent.

    ``0.0`` unless ``X-RateLimit-Remaining`` is at or under
    :data:`RATE_LIMIT_RESERVE` and ``X-RateLimit-Reset`` says when it refills.
    Header names are matched case-insensitively (httpx and curl_cffi both hand
    back case-insensitive mappings, but a plain dict in a test is not).
    """
    lowered = {str(key).lower(): value for key, value in headers.items()}
    remaining = _header_float(lowered, "x-ratelimit-remaining")
    reset = _header_float(lowered, "x-ratelimit-reset")
    if remaining is None or reset is None:
        return 0.0
    if remaining > RATE_LIMIT_RESERVE:
        return 0.0
    return max(0.0, min(reset, MAX_COOLDOWN_SECONDS))
