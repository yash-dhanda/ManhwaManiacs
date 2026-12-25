"""An httpx transport that retries a Cloudflare refusal as a real browser.

Cloudflare fingerprints the TLS handshake. Sites turn that check on without
notice, and from then on httpx is answered 403 while a browser is answered
normally: Asura's CDN did it in November 2026, and by December covers and
listings of several more sources had gone the same way, each looking "dead".
Sitting under the clients, this covers pages, AJAX posts and images at once.

Nothing about the request changes but the handshake: same URL, already checked
by the caller, and redirects are still handed back unfollowed so the client's
own redirect guard judges them.
"""

from __future__ import annotations

import threading
import time

import httpx
from curl_cffi.requests import Session
from curl_cffi.requests.exceptions import RequestException

#: How long a host that needed the browser handshake is asked that way first.
_STICKY_SECONDS = 3600.0
#: Ceiling for a body fetched this way; callers apply their own, lower, one.
_MAX_BODY_BYTES = 32 * 1024 * 1024
#: Decided by the handshake or by curl, and wrong if copied from httpx.
_OWNED_HEADERS = frozenset(
    {"host", "user-agent", "accept-encoding", "connection", "content-length"}
)
#: curl hands the body back decoded.
_STALE_RESPONSE_HEADERS = frozenset(
    {"content-encoding", "content-length", "transfer-encoding"}
)

_sticky_until: dict[str, float] = {}
_local = threading.local()


def _refused_by_cloudflare(response: httpx.Response) -> bool:
    if response.headers.get("cf-mitigated", "").lower() == "challenge":
        return True
    return (
        response.status_code == 403
        and "cloudflare" in response.headers.get("server", "").lower()
    )


def _session() -> Session:
    """One curl session per thread; they are not safe to share."""
    session = getattr(_local, "session", None)
    if session is None:
        session = _local.session = Session(impersonate="chrome131")
    return session


def _send_as_browser(request: httpx.Request) -> httpx.Response | None:
    """The browser's answer, or ``None`` if it was refused as well."""
    timeout = request.extensions.get("timeout", {}).get("read") or 30.0
    headers = {
        name: value
        for name, value in request.headers.items()
        if name.lower() not in _OWNED_HEADERS
    }
    try:
        reply = _session().request(
            request.method,
            str(request.url),
            headers=headers,
            data=request.read() or None,
            timeout=timeout,
            allow_redirects=False,
            stream=True,
        )
        try:
            if reply.status_code >= 400:
                return None
            body = bytearray()
            for chunk in reply.iter_content():
                body.extend(chunk)
                if len(body) > _MAX_BODY_BYTES:
                    return None
        finally:
            reply.close()
    except (RequestException, OSError):
        return None
    return httpx.Response(
        reply.status_code,
        headers=[
            (name, value)
            for name, value in reply.headers.multi_items()
            if name.lower() not in _STALE_RESPONSE_HEADERS and value is not None
        ],
        content=bytes(body),
        request=request,
    )


class BrowserFallbackTransport(httpx.HTTPTransport):
    """``HTTPTransport``, plus a second try as Chrome when Cloudflare says no."""

    def handle_request(self, request: httpx.Request) -> httpx.Response:
        host = request.url.host
        if _sticky_until.get(host, 0.0) > time.monotonic():
            answer = _send_as_browser(request)
            if answer is not None:
                return answer
            _sticky_until.pop(host, None)
            return super().handle_request(request)

        response = super().handle_request(request)
        if not _refused_by_cloudflare(response):
            return response
        answer = _send_as_browser(request)
        if answer is None:
            return response
        response.close()
        _sticky_until[host] = time.monotonic() + _STICKY_SECONDS
        return answer
