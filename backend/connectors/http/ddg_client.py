"""HTTP client for DDoS-Guard-protected HTML sources."""

from __future__ import annotations

import json
import secrets
import threading
import time
from typing import Any
from urllib.parse import urljoin

from curl_cffi.requests import Session

from connectors.http.client import (
    ascii_headers,
    RETRYABLE_STATUS,
    ConnectorHttpError,
    ResponseTooLargeError,
    is_retryable,
    read_capped,
    resolve_body_cap,
)
from connectors.http import egress
from connectors.http.pacing import (
    MAX_COOLDOWN_SECONDS,
    Cooldown,
    retry_after_seconds,
    window_exhausted_wait,
)
from connectors.http.redirect_policy import (
    allowed_redirect_hosts,
    send_with_redirect_validation,
)


#: First 429 backoff when the response carries no usable Retry-After.
BASE_429_BACKOFF_SECONDS = 5.0


def _serialize_params(params: dict[str, Any] | None) -> dict[str, str] | None:
    if not params:
        return None
    serialized: dict[str, str] = {}
    for key, value in params.items():
        if value is not None:
            serialized[key] = str(value)
    return serialized or None


def is_ddos_guard_challenge(html: str) -> bool:
    """Return True when HTML is a DDoS-Guard interstitial rather than site content."""
    lowered = html.lower()
    if "post-loop" in lowered or "entry-content" in lowered:
        return False
    return "ddos-guard" in lowered and "checking your browser" in lowered


class DdgSyncHttpClient:
    """Sync client using curl_cffi browser TLS impersonation and DDoS-Guard bypass."""

    def __init__(
        self,
        base_url: str,
        *,
        timeout: float = 30.0,
        max_retries: int = 3,
        min_interval: float = 0.21,
        burst: int = 1,
        headers: dict[str, str] | None = None,
        impersonate: str = "chrome131",
    ) -> None:
        self._base_url = base_url.rstrip("/")
        self._timeout = timeout
        self._max_retries = max_retries
        self._min_interval = min_interval
        # Token bucket (same shape as SyncConnectorHttpClient._rate_limit):
        # up to ``burst`` requests leave together, the long-run rate stays one
        # per ``min_interval``. burst=1 is the old hard-gap behaviour.
        self._burst = max(1, int(burst))
        self._tokens = float(self._burst)
        self._token_clock = time.monotonic()
        self._rate_lock = threading.Lock()
        self._seen_cooldown_epoch = 0
        self._rate_limit_strikes = 0
        # Shared by every thread: a 429, or the origin saying its window is
        # nearly spent, parks the whole client (connectors/http/pacing.py).
        self._cooldown = Cooldown()
        request_headers = {
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Accept-Language": "en-US,en;q=0.9",
            "Referer": f"{self._base_url}/",
        }
        if headers:
            request_headers.update(headers)
        self._headers = request_headers
        self._redirect_hosts = allowed_redirect_hosts(self._base_url)
        self._session = Session(impersonate=impersonate, **egress.curl_kwargs())
        domain = self._base_url.removeprefix("https://").removeprefix("http://").split("/")[0]
        # gallery-dl/kemono pattern: any __ddg2_ value satisfies the JS check screen.
        self._session.cookies.set(
            "__ddg2_",
            secrets.token_hex(8),
            domain=f".{domain.lstrip('.')}",
        )

    def _rate_limit(self) -> None:
        self._cooldown.wait()
        if self._min_interval <= 0:
            return
        while True:
            # Re-checked every pass: a thread that slept for its token must
            # not send into a cooldown another thread started meanwhile.
            self._cooldown.wait()
            with self._rate_lock:
                now = time.monotonic()
                epoch = self._cooldown.epoch
                if epoch != self._seen_cooldown_epoch:
                    # A cooldown happened since we last looked: drain the
                    # bucket so its end does not release a full burst at once.
                    self._seen_cooldown_epoch = epoch
                    self._tokens = 0.0
                    self._token_clock = now
                # Refill: one token per min_interval, capped at the burst size.
                self._tokens = min(
                    float(self._burst),
                    self._tokens + (now - self._token_clock) / self._min_interval,
                )
                self._token_clock = now
                if self._cooldown.remaining() > 0:
                    wait = 0.0
                elif self._tokens >= 1.0:
                    self._tokens -= 1.0
                    return
                else:
                    wait = (1.0 - self._tokens) * self._min_interval
            # Slept OUTSIDE the lock, so waiting threads do not serialize on
            # each other's sleeps the way the old gap-based limiter did.
            if wait > 0:
                time.sleep(wait)

    def _note_rate_limit(self, response: Any) -> None:
        """Stand the whole client down when the origin says its window is spent."""
        try:
            headers = dict(response.headers)
        except (TypeError, ValueError):
            return
        pause = window_exhausted_wait(headers)
        if pause > 0:
            self._cooldown.start(pause)
        if response.status_code == 429:
            asked = retry_after_seconds({k.lower(): v for k, v in headers.items()})
            if asked:
                self._cooldown.start(asked)
            else:
                # No usable header: escalate 5 s, 10 s, 20 s, capped at 30 s,
                # so repeated refusals back off instead of retrying every 5 s.
                with self._rate_lock:
                    strikes = self._rate_limit_strikes
                    self._rate_limit_strikes = strikes + 1
                self._cooldown.start(
                    min(MAX_COOLDOWN_SECONDS, BASE_429_BACKOFF_SECONDS * (2 ** min(strikes, 5)))
                )
        elif response.status_code < 400:
            with self._rate_lock:
                self._rate_limit_strikes = 0

    def _resolve_url(self, path: str) -> str:
        if path.startswith("http://") or path.startswith("https://"):
            return path
        return urljoin(f"{self._base_url}/", path.lstrip("/"))

    def get_text(
        self,
        path: str,
        *,
        params: dict[str, Any] | None = None,
    ) -> str:
        url = self._resolve_url(path)
        last_error: Exception | None = None

        for attempt in range(self._max_retries):
            self._rate_limit()
            try:
                response = send_with_redirect_validation(
                    self._session,
                    "GET",
                    url,
                    allowed_hosts=self._redirect_hosts,
                    params=_serialize_params(params),
                    headers=self._headers,
                    timeout=self._timeout,
                )
                if response.status_code in RETRYABLE_STATUS:
                    raise ConnectorHttpError(
                        f"Retryable HTTP {response.status_code}",
                        status_code=response.status_code,
                    )
                if response.status_code >= 400:
                    raise ConnectorHttpError(
                        f"Client error '{response.status_code} {response.reason}' for url '{url}'",
                        status_code=response.status_code,
                    )
                html = response.text
                if is_ddos_guard_challenge(html):
                    raise ConnectorHttpError(
                        "DDoS-Guard challenge blocked the request.",
                        status_code=403,
                        retryable=True,
                    )
                return html
            except (ConnectorHttpError, OSError) as exc:
                last_error = exc
                # Deterministic 4xx: same answer next time, so stop paying
                # for it (connectors.http.client.is_retryable).
                if not is_retryable(exc):
                    break
                if attempt + 1 >= self._max_retries:
                    break
                time.sleep(0.5 * (2**attempt))

        message = str(last_error) if last_error else "Unknown HTTP error"
        status_code = (
            last_error.status_code
            if isinstance(last_error, ConnectorHttpError)
            else None
        )
        raise ConnectorHttpError(message, status_code=status_code) from last_error

    def post_text(
        self,
        path: str,
        *,
        data: dict[str, str] | None = None,
        extra_headers: dict[str, str] | None = None,
    ) -> str:
        """POST form data and return the response text."""
        url = self._resolve_url(path)
        last_error: Exception | None = None
        headers = dict(self._headers)
        headers.setdefault("Accept", "application/json, text/javascript, */*; q=0.01")
        headers.setdefault("X-Requested-With", "XMLHttpRequest")
        if extra_headers:
            headers.update(ascii_headers(extra_headers) or {})

        for attempt in range(self._max_retries):
            self._rate_limit()
            try:
                response = send_with_redirect_validation(
                    self._session,
                    "POST",
                    url,
                    allowed_hosts=self._redirect_hosts,
                    data=data or {},
                    headers=headers,
                    timeout=self._timeout,
                )
                if response.status_code in RETRYABLE_STATUS:
                    raise ConnectorHttpError(
                        f"Retryable HTTP {response.status_code}",
                        status_code=response.status_code,
                    )
                if response.status_code >= 400:
                    raise ConnectorHttpError(
                        f"Client error '{response.status_code} {response.reason}' for url '{url}'",
                        status_code=response.status_code,
                    )
                return response.text
            except (ConnectorHttpError, OSError) as exc:
                last_error = exc
                # Deterministic 4xx: same answer next time, so stop paying
                # for it (connectors.http.client.is_retryable).
                if not is_retryable(exc):
                    break
                if attempt + 1 >= self._max_retries:
                    break
                time.sleep(0.5 * (2**attempt))

        message = str(last_error) if last_error else "Unknown HTTP error"
        status_code = (
            last_error.status_code
            if isinstance(last_error, ConnectorHttpError)
            else None
        )
        raise ConnectorHttpError(message, status_code=status_code) from last_error

    def post_json(
        self,
        path: str,
        *,
        data: dict[str, str] | None = None,
        extra_headers: dict[str, str] | None = None,
    ) -> Any:
        """POST form data and return the decoded JSON body."""
        url = self._resolve_url(path)
        last_error: Exception | None = None
        headers = dict(self._headers)
        headers.setdefault("Accept", "application/json, text/javascript, */*; q=0.01")
        headers.setdefault("X-Requested-With", "XMLHttpRequest")
        if extra_headers:
            headers.update(ascii_headers(extra_headers) or {})

        for attempt in range(self._max_retries):
            self._rate_limit()
            try:
                response = send_with_redirect_validation(
                    self._session,
                    "POST",
                    url,
                    allowed_hosts=self._redirect_hosts,
                    data=data or {},
                    headers=headers,
                    timeout=self._timeout,
                )
                if response.status_code in RETRYABLE_STATUS:
                    raise ConnectorHttpError(
                        f"Retryable HTTP {response.status_code}",
                        status_code=response.status_code,
                    )
                if response.status_code >= 400:
                    raise ConnectorHttpError(
                        f"Client error '{response.status_code} {response.reason}' for url '{url}'",
                        status_code=response.status_code,
                    )
                return json.loads(response.text)
            except (ConnectorHttpError, OSError, json.JSONDecodeError) as exc:
                last_error = exc
                if attempt + 1 >= self._max_retries:
                    break
                time.sleep(0.5 * (2**attempt))

        message = str(last_error) if last_error else "Unknown HTTP error"
        status_code = (
            last_error.status_code
            if isinstance(last_error, ConnectorHttpError)
            else None
        )
        raise ConnectorHttpError(message, status_code=status_code) from last_error

    def get_json(
        self,
        path: str,
        *,
        params: dict[str, Any] | None = None,
        extra_headers: dict[str, str] | None = None,
    ) -> Any:
        """GET JSON from an API path and return the decoded body."""
        url = self._resolve_url(path)
        last_error: Exception | None = None
        headers = dict(self._headers)
        headers["Accept"] = "application/json, text/plain, */*"
        if extra_headers:
            headers.update(ascii_headers(extra_headers) or {})

        for attempt in range(self._max_retries):
            self._rate_limit()
            try:
                response = send_with_redirect_validation(
                    self._session,
                    "GET",
                    url,
                    allowed_hosts=self._redirect_hosts,
                    params=_serialize_params(params),
                    headers=headers,
                    timeout=self._timeout,
                )
                self._note_rate_limit(response)
                if response.status_code in RETRYABLE_STATUS:
                    raise ConnectorHttpError(
                        f"Retryable HTTP {response.status_code}",
                        status_code=response.status_code,
                    )
                if response.status_code >= 400:
                    raise ConnectorHttpError(
                        f"Client error '{response.status_code} {response.reason}' for url '{url}'",
                        status_code=response.status_code,
                    )
                return json.loads(response.text)
            except (ConnectorHttpError, OSError, json.JSONDecodeError) as exc:
                last_error = exc
                # Deterministic 4xx (404 gone, 400 bad request): the same
                # answer next time, so do not pay 1.5 s of backoff to learn it
                # again. 429/5xx and transport errors still retry.
                if not is_retryable(exc):
                    break
                if attempt + 1 >= self._max_retries:
                    break
                if isinstance(exc, ConnectorHttpError) and exc.status_code == 429:
                    # The cooldown set above is the wait; _rate_limit() blocks on it.
                    continue
                time.sleep(0.5 * (2**attempt))

        message = str(last_error) if last_error else "Unknown HTTP error"
        status_code = (
            last_error.status_code
            if isinstance(last_error, ConnectorHttpError)
            else None
        )
        raise ConnectorHttpError(message, status_code=status_code) from last_error

    def get_bytes(
        self,
        url: str,
        *,
        extra_headers: dict[str, str] | None = None,
        max_bytes: int | None = None,
    ) -> tuple[str, bytes]:
        """GET a binary resource (e.g. CDN image) and return content-type + body.

        With a ceiling (``max_bytes``, or the one an enclosing ``body_byte_cap``
        set) the body is streamed and abandoned the moment it passes it, rather
        than buffered whole before anyone can look at its size.
        """
        max_bytes = resolve_body_cap(max_bytes)
        if not url.startswith("http://") and not url.startswith("https://"):
            url = self._resolve_url(url)
        last_error: Exception | None = None
        headers = dict(self._headers)
        headers["Accept"] = "image/avif,image/webp,image/apng,image/*,*/*;q=0.8"
        if extra_headers:
            headers.update(ascii_headers(extra_headers) or {})

        for attempt in range(self._max_retries):
            self._rate_limit()
            response = None
            try:
                response = self._session.get(
                    url,
                    headers=headers,
                    timeout=self._timeout,
                    allow_redirects=False,
                    **({"stream": True} if max_bytes is not None else {}),
                )
                if response.status_code in RETRYABLE_STATUS:
                    raise ConnectorHttpError(
                        f"Retryable HTTP {response.status_code}",
                        status_code=response.status_code,
                    )
                if response.status_code >= 400:
                    raise ConnectorHttpError(
                        f"Client error '{response.status_code} {response.reason}' for url '{url}'",
                        status_code=response.status_code,
                    )
                media_type = response.headers.get("content-type", "image/jpeg").split(";")[0]
                if max_bytes is None:
                    return media_type, response.content
                body = read_capped(
                    response.iter_content(),
                    response.headers.get("content-length"),
                    max_bytes,
                )
                return media_type, body
            except ResponseTooLargeError:
                raise
            except (ConnectorHttpError, OSError) as exc:
                last_error = exc
                # Deterministic 4xx: same answer next time, so stop paying
                # for it (connectors.http.client.is_retryable).
                if not is_retryable(exc):
                    break
                if attempt + 1 >= self._max_retries:
                    break
                time.sleep(0.5 * (2**attempt))
            finally:
                # A capped fetch is a live stream; abandoning it early (too
                # large, a bad status) must release the curl handle.
                if response is not None and max_bytes is not None:
                    response.close()

        message = str(last_error) if last_error else "Unknown HTTP error"
        status_code = (
            last_error.status_code
            if isinstance(last_error, ConnectorHttpError)
            else None
        )
        raise ConnectorHttpError(message, status_code=status_code) from last_error

    def close(self) -> None:
        self._session.close()
