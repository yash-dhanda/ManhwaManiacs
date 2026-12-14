"""``tests/fixtures/discover/*.json`` document the exact response shapes the
mobile client is built against; these tests keep them true.

A fixture matches a live response when the keys are the same all the way down
and every value has the same JSON type (``null`` matches anything: whether a
field is filled is the data's business, that it exists is the contract's).
"""

from __future__ import annotations

import json
from pathlib import Path

from tests.test_discover_api import WORLD_ITEM_KEYS, acct, al, api, paid  # noqa: F401  (fixtures)
from tests._discover_stubs import media

FIXTURES = Path(__file__).parent / "fixtures" / "discover"


def load(name: str):
    return json.loads((FIXTURES / name).read_text())


def same_shape(fixture, live, path="$", free=("answers",)):
    """Assert ``fixture`` and ``live`` have one shape; ``free`` keys hold
    caller-chosen content (the answers are keyed by question id)."""
    if fixture is None or live is None:
        return
    assert type(fixture) is type(live), f"{path}: {type(fixture).__name__} vs {type(live).__name__}"
    if isinstance(fixture, dict):
        assert fixture.keys() == live.keys(), f"{path}: {sorted(fixture)} vs {sorted(live)}"
        for key in fixture:
            if key not in free:
                same_shape(fixture[key], live[key], f"{path}.{key}", free)
    elif isinstance(fixture, list) and fixture and live:
        for got in live:
            same_shape(fixture[0], got, f"{path}[]", free)


def test_interview_fixture_is_the_live_shape(api):
    live = api.interview()
    same_shape(load("interview.json"), live)
    sample = load("interview.json")
    assert sample["total"] == len(sample["questions"]) == len(live["questions"])
    assert [q["id"] for q in sample["questions"]] == [q["id"] for q in live["questions"]]
    assert sample["answered"] == len(sample["answers"])
    assert {q["kind"] for q in sample["questions"]} == {"single", "multi", "scale", "text"}
    # Every answered id is a question; a single answer is an option id.
    by_id = {q["id"]: q for q in sample["questions"]}
    for qid, value in sample["answers"].items():
        if by_id[qid]["kind"] == "single":
            assert value in {o["id"] for o in by_id[qid]["options"]}
        if by_id[qid]["kind"] == "multi":
            assert set(value) <= {o["id"] for o in by_id[qid]["options"]}
    assert sample["next_id"] in by_id and sample["next_id"] not in sample["answers"] | dict.fromkeys(sample["skipped"])


def test_feed_page_fixture_is_the_live_shape(api, al):
    al.items = [media(1000 + i, tags=("Revenge",)) for i in range(12)]
    live = api.pages(3, limit=3)[2]
    sample = load("feed_page.json")
    same_shape(sample, live)
    same_shape(sample["items"][0], live["items"][0])
    assert set(sample["items"][0]) == WORLD_ITEM_KEYS
    assert sample["question"]["id"] and isinstance(sample["next_cursor"], str)
    # A fixture item with every optional part filled shows the nested shapes.
    assert any(i["why"] for i in sample["items"]) and any(i["available"] for i in sample["items"])
    assert any(i["platforms"] for i in sample["items"])


def test_swipe_fixture_is_the_live_shape(api):
    sample = load("swipe.json")
    body = sample["request"]
    live = api.swipe(body["anilist_id"], body["action"], body["genres"], body["tags"])
    same_shape(sample["response"], live)
    same_shape(sample["undo_response"], api.undo(body["anilist_id"]))
    assert sample["response"]["swiped"] == sample["undo_response"]["swiped"] + 1
