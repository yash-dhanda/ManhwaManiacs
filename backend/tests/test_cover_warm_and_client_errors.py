"""The covers the server prepares, and the error reports the apps send back."""

from __future__ import annotations

import json
import threading
from types import SimpleNamespace
from unittest.mock import patch

import httpx
import pytest

from connectors.http import browser_transport
from connectors.http.client import ascii_headers
from database.models import SourceBrowseCache
from services import client_error_log, cover_warm_service
from services.browse_service import BrowseService, _https


def _listing(source_id: str, *ids: str) -> str:
    return json.dumps(
        {"items": [{"id": i, "title": i, "cover_url": f"/sources/{source_id}/series/{i}/cover"} for i in ids]}
    )


def test_covers_take_turns_between_sources_and_never_repeat(client, as_user, make_user, make_profile, db_session):
    user = make_user("reader")
    profile = make_profile(user.id, "Main")
    for source_id, sort, ids in (
        ("asurascans", "", ("a1", "a2")),
        ("asurascans", "popular", ("a2", "a3")),
        ("mangadex", "", ("m1",)),
    ):
        db_session.add(
            SourceBrowseCache(source_id=source_id, sort=sort, genre="", page=1, payload=_listing(source_id, *ids))
        )
    # Neither a deeper page, a genre, nor a source that is gone is a front page.
    db_session.add(SourceBrowseCache(source_id="mangadex", sort="", genre="", page=2, payload=_listing("mangadex", "p2")))
    db_session.add(SourceBrowseCache(source_id="mangadex", sort="", genre="x", page=1, payload=_listing("mangadex", "g")))
    db_session.add(SourceBrowseCache(source_id="gone", sort="", genre="", page=1, payload=_listing("gone", "z")))
    db_session.commit()

    headers = {**as_user(user.id), "X-Profile-Id": str(profile.id)}
    covers = client.get("/sources/covers", headers=headers).json()["covers"]

    assert [c.split("/series/")[1] for c in covers] == ["a1/cover", "a2/cover", "m1/cover", "a3/cover"]


def test_a_client_error_is_written_down(client, as_user, make_user, tmp_path, monkeypatch):
    path = tmp_path / "client-errors.jsonl"
    monkeypatch.setattr(client_error_log, "log_path", lambda: path)
    user = make_user("reader")
    error = {"reference": "0a1b2c3d", "source": "rendering library", "type": "StateError", "message": "é" * 5}
    body = {"version": "1.0.6+64", "platform": "ios 1320x2868 27.2", "skin": "cinematic", "errors": [error]}

    assert client.post("/system/client-errors", json=body).status_code == 401
    assert client.post("/system/client-errors", json=body, headers=as_user(user.id)).status_code == 204
    too_many = {**body, "errors": [error] * 21}
    assert client.post("/system/client-errors", json=too_many, headers=as_user(user.id)).status_code == 422

    [line] = path.read_text(encoding="utf-8").splitlines()
    saved = json.loads(line)
    assert saved["user"] == user.id
    assert saved["errors"][0]["message"] == "é" * 5


def test_the_client_error_file_is_rotated(tmp_path, monkeypatch):
    path = tmp_path / "client-errors.jsonl"
    monkeypatch.setattr(client_error_log, "log_path", lambda: path)
    monkeypatch.setattr(client_error_log, "MAX_BYTES", 10)
    client_error_log.append(1, {"n": 1})
    client_error_log.append(1, {"n": 2})
    assert json.loads(path.read_text())["n"] == 2
    assert json.loads(path.with_suffix(".1.jsonl").read_text())["n"] == 1


def _warm(cover) -> int:
    """One source of ten covers, each answered by ``cover(series_id)``."""
    cache = SimpleNamespace(
        get_browse_page=lambda source_id, sort: {"items": [{"id": str(n)} for n in range(10)]},
        get_series_cover=lambda source_id, series_id, **_: cover(series_id),
    )
    with patch.object(cover_warm_service, "SourceCacheService", lambda db, browse: cache), patch.object(
        BrowseService, "list_browse_modes", lambda self, source_id: [{"id": "default"}]
    ):
        return cover_warm_service._warm_source("mangadex", threading.Event())


def test_warming_stops_at_a_source_that_refuses_its_covers():
    asked: list[str] = []

    def refuse(series_id: str):
        asked.append(series_id)
        raise RuntimeError("403")

    assert _warm(refuse) == 0
    assert len(asked) == 4


def test_one_broken_cover_does_not_stop_the_rest():
    def one_bad(series_id: str):
        if series_id == "3":
            raise RuntimeError("404")

    assert _warm(one_bad) == 9


@pytest.mark.parametrize(
    "url, expected",
    [("http://a.test/x.jpg", "https://a.test/x.jpg"), ("https://a.test/x.jpg", "https://a.test/x.jpg")],
)
def test_connector_images_are_asked_for_over_https(url, expected):
    assert _https(url) == expected


def test_a_non_ascii_header_is_percent_encoded():
    assert ascii_headers({"Referer": "https://a.test/ñ", "X": "plain"}) == {
        "Referer": "https://a.test/%C3%B1",
        "X": "plain",
    }


@pytest.fixture
def transport(monkeypatch):
    """The fallback transport over a scripted plain handshake."""
    browser_transport._sticky_until.clear()
    plain: list[httpx.Response] = []
    monkeypatch.setattr(httpx.HTTPTransport, "handle_request", lambda self, request: plain.pop(0))
    yield browser_transport.BrowserFallbackTransport(), plain
    browser_transport._sticky_until.clear()


def test_a_cloudflare_refusal_is_retried_as_a_browser(transport, monkeypatch):
    fallback, plain = transport
    asked: list[str] = []

    def browser(request):
        asked.append(str(request.url))
        return httpx.Response(200, content=b"ok")

    monkeypatch.setattr(browser_transport, "_send_as_browser", browser)
    plain.append(httpx.Response(403, headers={"server": "cloudflare"}))

    assert fallback.handle_request(httpx.Request("GET", "https://a.test/1")).status_code == 200
    # The host is remembered: no second refusal is spent finding out again.
    assert fallback.handle_request(httpx.Request("GET", "https://a.test/2")).status_code == 200
    assert asked == ["https://a.test/1", "https://a.test/2"]


def test_an_ordinary_403_and_a_refused_browser_are_left_alone(transport, monkeypatch):
    fallback, plain = transport
    monkeypatch.setattr(browser_transport, "_send_as_browser", lambda request: None)
    plain += [httpx.Response(403), httpx.Response(403, headers={"server": "cloudflare"})]
    request = httpx.Request("GET", "https://a.test/1")

    assert fallback.handle_request(request).status_code == 403
    assert fallback.handle_request(request).status_code == 403
    assert not browser_transport._sticky_until
