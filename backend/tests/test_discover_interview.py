"""The Discover interview and the feed's pure rules: no database, no network.

Pinned: the catalogue is the right size and shape; every kind of value is
validated; skipping and answering interact the way the contract says; and every
question changes something real -- a filter, a ranking weight or a candidate
lane -- in the spec ``build_spec`` makes and in what ``hard_filter``,
``score`` and ``build_lanes`` do with it.
"""

from __future__ import annotations

import base64
import json

import pytest

from core.errors import AppError
from services import discover_feed as feed
from services import discover_interview as iv
from services.taste_service import STYLES
from tests._discover_stubs import media

YEAR = 2026


def spec(answers=None, **kw):
    return iv.build_spec(answers or {}, year=YEAR, **kw)


def passes(m, s):
    return feed.hard_filter(m, s, YEAR)


# --- the catalogue --------------------------------------------------------------------


def test_the_catalogue_is_about_twenty_five_well_formed_questions():
    assert iv.TOTAL == 25
    assert len({q.id for q in iv.QUESTIONS}) == 25
    assert sorted(q.priority for q in iv.QUESTIONS) == list(range(1, 26))
    for q in iv.QUESTIONS:
        pub = q.public()
        assert set(pub) == {"id", "group", "prompt", "kind", "options", "scale", "max_choices", "max_text", "priority"}
        assert q.kind in ("single", "multi", "scale", "text")
        if q.kind in ("single", "multi"):
            assert len(q.options) >= 2 and len({o.id for o in q.options}) == len(q.options)
            assert pub["scale"] is None and pub["max_text"] is None
        if q.kind == "multi":
            assert 1 <= q.max_choices <= len(q.options)
        if q.kind == "scale":
            assert pub["scale"] == {"min": 1, "max": 5, "low": q.scale.low, "high": q.scale.high}
            assert pub["options"] == []
        if q.kind == "text":
            assert q.max_text == 5 and pub["options"] == []


def test_the_catalogue_covers_what_the_owner_asked_for():
    ids = {q.id for q in iv.QUESTIONS}
    assert ids >= {
        "formats", "genres_loved", "genres_liked", "genres_avoid", "themes_loved", "mood", "pacing",
        "art_style", "length", "status", "recency", "country", "protagonist", "romance_level",
        "action_level", "violence_level", "adult_comfort", "deal_breakers", "favourite_titles",
        "disliked_titles", "discovery", "popularity", "min_rating", "availability",
    }
    assert {o.id for o in iv.BY_ID["art_style"].options} == set(STYLES)
    assert {o.id for o in iv.BY_ID["length"].options} == {"short", "medium", "long", "epic", "any"}
    assert {o.id for o in iv.BY_ID["themes_loved"].options} >= {
        "regression", "murim", "system", "isekai", "reincarnation", "revenge", "villainess",
        "school", "tower", "game_world", "overpowered", "underdog",
    }
    assert {o.id for o in iv.BY_ID["mood"].options} == {
        "dark", "wholesome", "funny", "intense", "emotional", "mind_games", "chill",
    }
    assert "Hentai" not in {o.id for o in iv.BY_ID["genres_loved"].options}


# --- validation ---------------------------------------------------------------------------


@pytest.mark.parametrize(
    "qid, value",
    [
        ("status", "ongoing_ok"),
        ("formats", ["manhwa", "novel"]),
        ("formats", []),
        ("romance_level", 5),
        ("favourite_titles", "Solo Leveling, Tower of God"),
    ],
)
def test_good_values_are_stored(qid, value):
    answers, skipped = iv.apply_patch({}, [], {qid: value}, [])
    assert answers == {qid: value if qid != "favourite_titles" else "Solo Leveling, Tower of God"}
    assert skipped == []


@pytest.mark.parametrize(
    "qid, value",
    [
        ("status", "sometimes"),
        ("status", ["completed_only"]),
        ("status", 3),
        ("formats", "manhwa"),
        ("formats", ["comic"]),
        ("formats", ["manhwa", 3]),
        ("genres_loved", ["Action", "Romance", "Drama", "Comedy", "Fantasy", "Horror"]),  # cap is 5
        ("romance_level", 0),
        ("romance_level", 6),
        ("romance_level", 3.5),
        ("romance_level", "3"),
        ("romance_level", True),
        ("favourite_titles", "x" * 201),
        ("favourite_titles", "a, b, c, d, e, f"),
        ("favourite_titles", ["a"]),
        ("favourite_titles", 7),
    ],
)
def test_bad_values_are_422_taste_invalid(qid, value):
    with pytest.raises(AppError) as err:
        iv.apply_patch({}, [], {qid: value}, [])
    assert (err.value.status_code, err.value.code) == (422, "taste_invalid")


def test_unknown_question_ids_are_422_in_answers_and_in_skipped():
    for answers, skipped in (({"nope": 1}, []), ({}, ["nope"]), ({"nope": None}, [])):
        with pytest.raises(AppError) as err:
            iv.apply_patch({}, [], answers, skipped)
        assert err.value.code == "taste_invalid"


def test_a_multi_answer_drops_repeats_and_keeps_order():
    answers, _ = iv.apply_patch({}, [], {"formats": ["novel", "manhwa", "novel"]}, [])
    assert answers["formats"] == ["novel", "manhwa"]


def test_titles_are_split_squeezed_and_deduplicated():
    assert iv.titles_in("  Solo   Leveling ,solo leveling,\nTower of God,, ") == ["Solo Leveling", "Tower of God"]
    answers, _ = iv.apply_patch({}, [], {"favourite_titles": "a,  b ,A"}, [])
    assert answers["favourite_titles"] == "a, b"


def test_one_bad_value_applies_nothing():
    stored = {"status": "ongoing_ok"}
    with pytest.raises(AppError):
        iv.apply_patch(stored, [], {"length": "short", "status": "bogus"}, [])
    assert stored == {"status": "ongoing_ok"}


def test_null_clears_an_answer_and_a_skip():
    answers, skipped = iv.apply_patch({"status": "ongoing_ok"}, ["length"], {"status": None, "length": None}, [])
    assert answers == {} and skipped == []
    answers, _ = iv.apply_patch({"favourite_titles": "a"}, [], {"favourite_titles": "   "}, [])
    assert answers == {}


def test_skipping_and_answering_interact():
    answers, skipped = iv.apply_patch({}, [], {}, ["length", "pacing", "length"])
    assert skipped == ["length", "pacing"]
    answers, skipped = iv.apply_patch(answers, skipped, {"pacing": "fast"}, [])
    assert answers == {"pacing": "fast"} and skipped == ["length"]
    # An answer in the same body wins over a skip of the same question.
    answers, skipped = iv.apply_patch({}, [], {"length": "short"}, ["length"])
    assert answers == {"length": "short"} and skipped == []
    # An answered question is not skipped by a later skip either.
    answers, skipped = iv.apply_patch({"length": "short"}, [], {}, ["length"])
    assert answers == {"length": "short"} and skipped == []


# --- order and the view -------------------------------------------------------------------


def test_next_is_the_first_unanswered_unskipped_by_priority():
    assert iv.next_question({}, []).id == "formats"
    assert iv.next_question({"formats": ["manhwa"]}, []).id == "genres_loved"
    assert iv.next_question({"formats": ["manhwa"]}, ["genres_loved"]).id == "genres_avoid"
    order = sorted(iv.QUESTIONS, key=lambda q: q.priority)
    done = {q.id: None for q in order}
    assert iv.next_question(done, []) is None
    assert iv.next_question({}, [q.id for q in order]) is None


def test_the_view_counts_answers_and_lists_skips_in_catalogue_order():
    body = iv.view({"status": "ongoing_ok", "formats": ["manga"]}, ["pacing", "length"])
    assert body["answered"] == 2 and body["total"] == 25
    assert list(body["answers"]) == ["formats", "status"]
    assert body["skipped"] == ["length", "pacing"]
    assert body["next_id"] == "genres_loved"
    assert len(body["questions"]) == 25


def test_an_adaptive_follow_up_follows_what_the_swipes_lean_on():
    # Nothing leaning: plain priority order.
    assert iv.adaptive_next({}, [], {}, {}).id == "formats"
    # Romance keeps being refused: ask about romance first.
    assert iv.adaptive_next({}, [], {"romance": -0.7}, {}).id == "romance_level"
    # A tag counts too, and so does liking.
    assert iv.adaptive_next({}, [], {}, {"cheating": -0.6}).id == "deal_breakers"
    assert iv.adaptive_next({}, [], {"action": 0.8}, {}).id == "action_level"
    # A weak lean does not jump the queue; an answered or skipped question is not asked.
    assert iv.adaptive_next({}, [], {"romance": -0.2}, {}).id == "formats"
    assert iv.adaptive_next({"romance_level": 2}, [], {"romance": -0.7}, {}).id == "formats"
    assert iv.adaptive_next({}, ["romance_level"], {"romance": -0.7}, {}).id == "formats"
    everything = {q.id: None for q in iv.QUESTIONS}
    assert iv.adaptive_next(everything, [], {"romance": -1.0}, {}) is None


def test_affinities_lean_with_agreement_and_never_pass_one():
    genre, tag = iv.affinities([(1.0, ["Action"], ["Regression"])])
    assert 0.3 < genre["action"] < 0.35 and tag["regression"] == genre["action"]
    many, _ = iv.affinities([(1.0, ["Action"], [])] * 50)
    assert 0.99 < many["action"] <= 1.0
    mixed, _ = iv.affinities([(1.0, ["Action"], []), (-1.0, ["Action"], [])])
    assert "action" not in mixed
    neg, _ = iv.affinities([(-1.0, [" Romance "], [])] * 3)
    assert neg["romance"] < -0.7


# --- each answer changes the spec --------------------------------------------------------


def test_formats_set_the_scope_and_filter_the_results():
    assert [s.country for s in spec({"formats": ["manhwa"]}).scopes] == ["KR"]
    assert [s.country for s in spec({"formats": ["manga", "manhua"]}).scopes] == ["JP", "CN"]
    assert [s.country for s in spec().scopes] == ["KR", "JP", "CN"]  # nothing said: every comic
    novel = spec({"formats": ["manhwa", "novel"]}, novels_enabled=True)
    assert [(s.country, s.formats) for s in novel.scopes] == [("KR", iv.COMIC_FORMATS), (None, ("NOVEL",))]
    # Novels are off on this deployment: the choice is dropped, not an error.
    assert [s.country for s in spec({"formats": ["novel"]}).scopes] == ["KR", "JP", "CN"]
    s = spec({"formats": ["manhwa"]})
    assert passes(media(1, country="KR"), s)
    assert not passes(media(2, country="JP"), s)
    assert not passes(media(3, country="KR", fmt="NOVEL"), s)
    assert not passes(media(4, country="KR", fmt="TV"), s)


def test_the_taste_formats_stand_in_for_an_unanswered_question():
    assert [s.country for s in spec({}, taste={"formats": ["manhua"]}).scopes] == ["CN"]
    assert [s.country for s in spec({"formats": ["manga"]}, taste={"formats": ["manhua"]}).scopes] == ["JP"]


def test_country_narrows_the_formats_and_decides_when_they_disagree():
    both = spec({"formats": ["manhwa", "manga"], "country": ["japan"]})
    assert [s.country for s in both.scopes] == ["JP"]
    assert [s.country for s in spec({"formats": ["manhwa"], "country": ["china"]}).scopes] == ["CN"]
    assert [s.country for s in spec({"country": ["korea", "japan"]}).scopes] == ["KR", "JP"]
    other = spec({"country": ["other"]})
    assert [s.country for s in other.scopes] == sorted(iv.OTHER_COUNTRIES)
    assert passes(media(1, country="TW"), other) and not passes(media(2, country="KR"), other)
    novels = spec({"formats": ["novel"], "country": ["korea"]}, novels_enabled=True)
    assert [(s.country, s.formats) for s in novels.scopes] == [("KR", ("NOVEL",))]


@pytest.mark.parametrize(
    "answer, kept, dropped, server",
    [
        ("completed_only", "FINISHED", "RELEASING", ["FINISHED"]),
        ("ongoing_only", "RELEASING", "FINISHED", ["RELEASING"]),
    ],
)
def test_status_is_a_filter_and_narrows_the_query(answer, kept, dropped, server):
    s = spec({"status": answer})
    assert passes(media(1, status=kept), s) and not passes(media(2, status=dropped), s)
    assert not passes(media(3, status="HIATUS"), s)
    assert s.server_filters()["status_in"] == server


def test_ongoing_ok_and_no_answer_filter_nothing_but_unreleased():
    for s in (spec({"status": "ongoing_ok"}), spec()):
        assert all(passes(media(i, status=st), s) for i, st in enumerate(("FINISHED", "RELEASING", "HIATUS", "CANCELLED"), 1))
        assert not passes(media(9, status="NOT_YET_RELEASED"), s)
        assert "status_in" not in s.server_filters()


@pytest.mark.parametrize(
    "answer, chapters, ok",
    [
        ("short", 29, True), ("short", 30, False),
        ("medium", 29, False), ("medium", 30, True), ("medium", 99, True), ("medium", 100, False),
        ("long", 99, False), ("long", 100, True), ("long", 299, True), ("long", 300, False),
        ("epic", 299, False), ("epic", 300, True), ("epic", 1200, True),
        ("any", 1, True), ("any", 5000, True),
    ],
)
def test_length_is_a_filter_on_chapter_count(answer, chapters, ok):
    assert passes(media(1, chapters=chapters), spec({"length": answer})) is ok


def test_a_series_with_no_chapter_count_passes_the_length_filter():
    # AniList leaves ongoing series blank; the count is not known, not zero.
    assert passes(media(1, chapters=None), spec({"length": "short"}))
    assert passes(media(1, chapters=None), spec({"length": "epic"}))


def test_recency_is_a_filter_on_the_start_year_and_narrows_the_query():
    recent, classics = spec({"recency": "recent"}), spec({"recency": "classics"})
    assert passes(media(1, year=2023), recent) and not passes(media(2, year=2022), recent)
    assert passes(media(3, year=2016), classics) and not passes(media(4, year=2017), classics)
    assert not passes(media(5, year=None), recent) and not passes(media(6, year=None), classics)
    assert recent.server_filters()["started_after"] == 2023 * 10000 - 1
    assert classics.server_filters()["started_before"] == 2017 * 10000
    assert passes(media(7, year=None), spec({"recency": "any"}))


def test_min_rating_is_a_filter_and_narrows_the_query():
    s = spec({"min_rating": "7"})
    assert passes(media(1, score=70), s) and not passes(media(2, score=69), s)
    assert not passes(media(3, score=None), s)  # unrated cannot be shown to clear a bar
    assert s.server_filters()["min_score"] == 70
    assert passes(media(4, score=None), spec({"min_rating": "any"}))
    assert "min_score" not in spec({"min_rating": "any"}).server_filters()


def test_loved_and_liked_genres_lead_the_lanes_and_avoided_ones_beat_both():
    s = spec({"genres_loved": ["Action", "Drama"], "genres_liked": ["Comedy", "Action"],
              "genres_avoid": ["Drama", "Horror"]})
    assert s.loved_order == ("Action",) and s.liked_order == ("Comedy",)
    assert s.avoid == {"drama", "horror"}
    assert not passes(media(1, genres=("Action", "Drama")), s)
    assert not passes(media(2, genres=("Horror",)), s)
    assert passes(media(3, genres=("Action",)), s)
    fit, _, explore = feed.build_lanes(s)
    assert list(dict.fromkeys(lane.args.get("genre") for lane in fit)) == ["Action", "Comedy"]
    # Nothing said about a genre is the only thing the explore lanes try.
    asked = {lane.args["genre"] for lane in explore}
    assert not asked & {"Action", "Comedy", "Drama", "Horror"} and asked


def test_onboarding_genre_weights_count_like_interview_answers():
    s = spec({}, taste={"genres": {"Romance": 2, "Comedy": 1, "Horror": -1}})
    assert s.loved_order == ("Romance",) and s.liked_order == ("Comedy",) and s.avoid == {"horror"}


def test_loved_genres_rank_above_liked_above_nothing():
    s = spec({"genres_loved": ["Action"], "genres_liked": ["Comedy"]})
    loved, liked, none = (media(i, genres=(g,)) for i, g in enumerate(("Action", "Comedy", "Mystery"), 1))
    assert feed.score(loved, s) > feed.score(liked, s) > feed.score(none, s)


def test_themes_are_lanes_and_a_ranking_weight():
    s = spec({"themes_loved": ["murim", "regression"]})
    assert s.tag_lanes == ("Martial Arts", "Time Manipulation")
    fit, _, _ = feed.build_lanes(s)
    assert {lane.args.get("tag") for lane in fit} == {"Martial Arts", "Time Manipulation"}
    on, off = media(1, tags=("Martial Arts",)), media(2, tags=("School",))
    assert feed.score(on, s) > feed.score(off, s) + 0.5
    # A spoiler tag counts for matching, a card never shows it.
    assert "regression" in iv._folded(iv.THEMES["regression"][3])


def test_setting_is_a_lane_and_a_ranking_weight():
    s = spec({"setting": ["school", "sci_fi"]})
    fit, _, _ = feed.build_lanes(s)
    assert {lane.args.get("tag") for lane in fit} >= {"School", "Space"}
    assert feed.score(media(1, tags=("School",)), s) > feed.score(media(2, tags=()), s)
    assert feed.score(media(3, genres=("Sci-Fi",)), s) > feed.score(media(4, genres=("Drama",)), s)


def test_protagonist_is_a_lane_and_a_ranking_weight():
    s = spec({"protagonist": "female"})
    fit, _, _ = feed.build_lanes(s)
    assert {lane.args.get("tag") for lane in fit} == {"Female Protagonist"}
    assert feed.score(media(1, tags=("Female Protagonist",)), s) > feed.score(media(2, tags=("Male Protagonist",)), s)
    assert spec({"protagonist": "any"}).protagonist_tags == frozenset()
    assert feed.score(media(3, tags=("Ensemble Cast",)), spec({"protagonist": "ensemble"})) > feed.score(
        media(4), spec({"protagonist": "ensemble"})
    )


def test_mood_is_a_ranking_weight_and_adds_a_lane_per_mood():
    dark = spec({"mood": ["dark"]})
    assert feed.score(media(1, genres=("Horror",)), dark) > feed.score(media(2, genres=("Comedy",)), dark)
    assert feed.score(media(3, genres=("Comedy",)), spec({"mood": ["funny"]})) > feed.score(
        media(4, genres=("Horror",)), spec({"mood": ["funny"]})
    )
    assert feed.score(media(5, genres=("Drama",), tags=("Tragedy",)), spec({"mood": ["emotional"]})) > feed.score(
        media(6, genres=("Action",)), spec({"mood": ["emotional"]})
    )
    fit, _, _ = feed.build_lanes(spec({"mood": ["funny", "chill"]}))
    assert {lane.args.get("genre") for lane in fit} == {"Comedy", "Slice of Life"}


def test_pacing_is_a_ranking_weight():
    slow, fast = spec({"pacing": "slow"}), spec({"pacing": "fast"})
    calm, busy = media(1, genres=("Slice of Life",)), media(2, genres=("Action", "Thriller"))
    assert feed.score(calm, slow) > feed.score(busy, slow)
    assert feed.score(busy, fast) > feed.score(calm, fast)
    assert feed.score(calm, spec()) == feed.score(calm, spec({"pacing": None} if False else {}))


def test_art_style_is_a_ranking_weight_and_the_taste_styles_stand_in():
    cn = media(1, country="CN", genres=("Drama",))
    kr = media(2, country="KR", genres=("Drama",))
    assert feed.score(cn, spec({"art_style": ["manhua-3d"]})) > feed.score(kr, spec({"art_style": ["manhua-3d"]}))
    noir = spec({"art_style": ["noir"]})
    assert feed.score(media(3, genres=("Mystery",)), noir) > feed.score(media(4, genres=("Comedy",)), noir)
    old = spec({"art_style": ["retro"]})
    assert feed.score(media(5, year=2004), old) > feed.score(media(6, year=2024), old)
    assert spec({}, taste={"styles": ["chibi"]}).style_genres == {"comedy"}


@pytest.mark.parametrize("question, genre", [("romance_level", "Romance"), ("action_level", "Action")])
def test_romance_and_action_levels_push_a_genre_up_or_down(question, genre):
    card, other = media(1, genres=(genre,)), media(2, genres=("Mystery",))
    low, mid, high = (spec({question: v}) for v in (1, 3, 5))
    assert feed.score(card, low) < feed.score(card, mid) < feed.score(card, high)
    # The other card is untouched by the level.
    assert feed.score(other, low) == feed.score(other, mid) == feed.score(other, high)


def test_violence_is_a_filter_at_the_bottom_of_the_scale_and_a_weight_at_the_top():
    gory = media(1, tags=("Gore",))
    horror = media(2, genres=("Horror",))
    mild = media(3, genres=("Action",))
    one, two, three, five = (spec({"violence_level": v}) for v in (1, 2, 3, 5))
    assert not passes(gory, one) and not passes(horror, one) and passes(mild, one)
    assert not passes(gory, two) and passes(horror, two)
    assert passes(gory, three) and passes(gory, five)
    assert feed.score(gory, five) > feed.score(gory, three)
    assert not passes(media(4, tags=("Torture",)), two) and not passes(media(5, tags=("Violence",)), two)


@pytest.mark.parametrize(
    "breaker, kwargs",
    [
        ("harem", {"tags": ("Harem",)}),
        ("harem", {"tags": ("Reverse Harem",)}),
        ("love_triangle", {"tags": ("Love Triangle",)}),
        ("cheating", {"tags": ("Cheating",)}),
        ("tragic_ending", {"tags": ("Tragedy",)}),
        ("torture", {"tags": ("Torture",)}),
        ("gore", {"tags": ("Gore",)}),
        ("sexual_violence", {"tags": ("Rape",)}),
        ("bullying", {"tags": ("Bullying",)}),
        ("hiatus_prone", {"status": "HIATUS"}),
        ("hiatus_prone", {"status": "CANCELLED"}),
    ],
)
def test_each_deal_breaker_removes_what_it_names(breaker, kwargs):
    s = spec({"deal_breakers": [breaker]})
    assert not passes(media(1, **kwargs), s)
    assert passes(media(2), s)
    assert passes(media(3, **kwargs), spec())


def test_a_deal_breaker_sees_spoiler_tags_too():
    assert not passes(media(1, spoiler_tags=("Harem",)), spec({"deal_breakers": ["harem"]}))


def test_every_deal_breaker_option_names_something_to_filter_on():
    for option in iv.BY_ID["deal_breakers"].options:
        _, _, tags, genres, statuses = iv.DEAL_BREAKERS[option.id]
        assert tags or genres or statuses


ADULT = {"adult": True, "genres": ("Action", "Hentai")}


@pytest.mark.parametrize(
    "gate_open, comfort, shown",
    [
        (False, None, False), (False, "open", False), (False, "mild", False), (False, "none", False),
        (True, None, True), (True, "open", True), (True, "mild", False), (True, "none", False),
    ],
)
def test_adult_comfort_only_narrows_and_never_opens_a_closed_gate(gate_open, comfort, shown):
    s = spec({"adult_comfort": comfort} if comfort else {}, gate_open=gate_open)
    assert passes(media(1, **ADULT), s) is shown
    assert s.server_filters().get("adult") is (None if shown else False)
    assert passes(media(2, adult=True), s) is shown


def test_none_also_refuses_ecchi_and_mild_allows_it():
    ecchi = media(1, genres=("Comedy", "Ecchi"))
    assert not passes(ecchi, spec({"adult_comfort": "none"}, gate_open=True))
    assert passes(ecchi, spec({"adult_comfort": "mild"}, gate_open=True))
    assert passes(ecchi, spec({"adult_comfort": "open"}, gate_open=True))


@pytest.mark.parametrize("gate_open", [False, True])
@pytest.mark.parametrize(
    "kwargs",
    [
        {"genres": ("Action", "Lolicon")},
        {"genres": ("Shotacon",)},
        {"tags": ("Lolicon",)},
        {"tags": ("Oppai Loli",)},
        {"tags": ("Shota-con",)},
        {"spoiler_tags": ("Shotacon",)},
    ],
)
def test_a_prohibited_tag_is_never_shown_gate_or_no_gate(gate_open, kwargs):
    for answers in ({}, {"adult_comfort": "open"}, {"genres_loved": ["Action"]}):
        assert not passes(media(1, **kwargs), spec(answers, gate_open=gate_open))
    assert passes(media(2, tags=("Lolita Fashion",)), spec(gate_open=gate_open))


def test_the_server_never_asks_for_adult_series_unless_both_gate_and_comfort_allow():
    assert spec(gate_open=False).server_filters()["adult"] is False
    assert "adult" not in spec(gate_open=True).server_filters()
    fit, trend, explore = feed.build_lanes(spec(gate_open=False))
    assert all(lane.args["adult"] is False for lane in fit + trend + explore)


@pytest.mark.parametrize(
    "answer, ratio",
    [("safe", 0.1), ("mix", 0.25), ("surprise", 0.55), (None, 0.25)],
)
def test_discovery_sets_the_exploration_share_once_there_is_something_to_go_on(answer, ratio):
    rich = {"genres_loved": ["Action", "Drama"], "themes_loved": ["murim", "isekai"], "genres_liked": ["Comedy"]}
    s = spec({**rich, **({"discovery": answer} if answer else {})}, seed_ids=[1, 2])
    assert s.signal > 0.9 and s.explore_ratio == ratio


def test_with_little_to_go_on_half_the_page_is_exploration_whatever_was_said():
    assert spec({"discovery": "safe"}).explore_ratio == 0.5
    assert spec({"discovery": "safe"}, positive_swipes=4).explore_ratio < 0.5
    assert iv.explore_ratio("surprise", 0.0) == 0.55
    assert iv.explore_ratio("safe", 1.0) == 0.1


def test_popularity_sorts_the_lanes_caps_gems_and_weighs_the_score():
    gems, known = spec({"popularity": "gems", "genres_loved": ["Action"]}), spec({"popularity": "known", "genres_loved": ["Action"]})
    assert passes(media(1, popularity=29999), gems) and not passes(media(2, popularity=30001), gems)
    assert passes(media(3, popularity=90000), known) and passes(media(4, popularity=None), gems)
    assert gems.server_filters()["pop_max"] == iv.GEM_POPULARITY_MAX and "pop_max" not in known.server_filters()
    fit_gems, trend_gems, _ = feed.build_lanes(gems)
    fit_known, trend_known, _ = feed.build_lanes(known)
    assert fit_gems[0].args["sort"] == trend_gems[0].args["sort"] == "SCORE_DESC"
    assert fit_known[0].args["sort"] == "POPULARITY_DESC" and trend_known[0].args["sort"] == "TRENDING_DESC"
    big, small = media(5, popularity=80000), media(6, popularity=2000)
    assert feed.score(small, gems) > feed.score(big, gems)
    assert feed.score(big, known) > feed.score(small, known)


def test_the_availability_answer_sets_the_flag():
    assert spec({"availability": "mine_only"}).available_only is True
    assert spec({"availability": "anywhere"}).available_only is False
    assert spec().available_only is False


def test_favourites_and_swipes_become_seeds_in_order_without_repeats():
    s = spec({}, seed_ids=[7, 8, 7, 9])
    assert s.seed_ids == (7, 8, 9)
    assert spec({}, seed_ids=[1, 2, 3]).signal > spec({}).signal


def test_learned_affinities_move_the_score_and_a_refusal_survives_exploration():
    s = spec({}, genre_aff={"romance": -0.9, "action": 0.9}, tag_aff={"harem": -0.9})
    assert feed.score(media(1, genres=("Action",)), s) > feed.score(media(2, genres=("Comedy",)), s)
    assert feed.score(media(3, genres=("Romance",)), s) < feed.score(media(4, genres=("Comedy",)), s)
    assert feed.score(media(5, tags=("Harem",)), s) < feed.score(media(6), s)
    # An explore slot ignores what they asked for but not what they refused.
    assert feed.score(media(7, genres=("Action",)), s, explore=True) == feed.score(media(8, genres=("Comedy",)), s, explore=True)
    assert feed.score(media(9, genres=("Romance",)), s, explore=True) < feed.score(media(10, genres=("Comedy",)), s, explore=True)


def test_a_recommendation_edge_raises_the_score():
    assert feed.score(media(1), spec(), rec=1.0) > feed.score(media(1), spec(), rec=0.0)


# --- lanes and the cursor ------------------------------------------------------------------------


def test_lane_keys_name_the_whole_query():
    a = feed.build_lanes(spec({"genres_loved": ["Action"], "status": "completed_only"}))
    b = feed.build_lanes(spec({"genres_loved": ["Action"]}))
    assert {l.key for l in a[0]}.isdisjoint({l.key for l in b[0]})
    assert [l.key for l in feed.build_lanes(spec({"genres_loved": ["Action"]}))[0]] == [l.key for l in b[0]]


def test_a_spec_with_no_taste_still_has_lanes_to_walk():
    fit, trend, explore = feed.build_lanes(spec())
    assert fit == [] and len(trend) == 3 and len(explore) == feed.EXPLORE_FACETS * 3


def test_cursor_round_trips():
    state = feed.DeckState(n=3, lanes={"abcd1234": 4, "ffff0000": -1}, frontier=[5, 6], expanded=[1, 2, 3])
    got = feed.DeckState.decode(state.encode(), {"abcd1234", "ffff0000"})
    assert (got.n, got.lanes, got.frontier, got.expanded) == (3, state.lanes, [5, 6], [1, 2, 3])
    assert feed.DeckState.decode(state.encode(), {"abcd1234"}).lanes == {"abcd1234": 4}  # a lane the answers retired


def _cursor(payload) -> str:
    raw = json.dumps(payload).encode() if not isinstance(payload, bytes) else payload
    return base64.urlsafe_b64encode(raw).decode().rstrip("=")


GOOD = {"v": 1, "n": 1, "l": {"a": 1}, "f": [1], "x": [2]}


@pytest.mark.parametrize(
    "cursor",
    [
        None, "", "garbage", "!!!!", "e30", _cursor([1]), _cursor(b"\xff\xfe"), _cursor("str"),
        _cursor({**GOOD, "v": 2}), _cursor({**GOOD, "n": -1}), _cursor({**GOOD, "n": "1"}),
        _cursor({**GOOD, "n": True}), _cursor({**GOOD, "n": 10**9}), _cursor({**GOOD, "l": []}),
        _cursor({**GOOD, "l": {"a": 101}}), _cursor({**GOOD, "l": {"a": -2}}), _cursor({**GOOD, "l": {"a": "1"}}),
        _cursor({**GOOD, "l": {"k" * 17: 1}}), _cursor({**GOOD, "l": {str(i): 1 for i in range(201)}}),
        _cursor({**GOOD, "f": list(range(1, 42))}), _cursor({**GOOD, "f": ["a"]}), _cursor({**GOOD, "f": [0]}),
        _cursor({**GOOD, "f": [2**40]}), _cursor({**GOOD, "x": list(range(1, 123))}), _cursor({**GOOD, "x": None}),
        _cursor({k: v for k, v in GOOD.items() if k != "x"}), "A" * 5000,
        _cursor(b"[" * 3000), _cursor(b'{"v":1,"n":1,"l":{},"f":' + b"[" * 2000 + b"]" * 2000 + b',"x":[]}'),
    ],
)
def test_a_cursor_that_is_not_ours_starts_the_deck_over(cursor):
    assert feed.DeckState.decode(cursor, {"a"}) is None


def test_a_good_cursor_is_accepted_and_deduplicated():
    got = feed.DeckState.decode(_cursor({**GOOD, "f": [3, 3, 4]}), {"a"})
    assert got.frontier == [3, 4]


def test_a_card_is_on_profile_by_what_it_is_not_by_the_lane_it_came_from():
    s = spec({"genres_loved": ["Action"], "themes_loved": ["murim"], "mood": ["funny"]},
             genre_aff={"mystery": 0.5}, tag_aff={"revenge": 0.4})
    for on in (media(1, genres=("Action",)), media(2, tags=("Martial Arts",)), media(3, genres=("Comedy",)),
               media(4, genres=("Mystery",)), media(5, tags=("Revenge",))):
        assert feed.matches_profile(on, s), on["id"]
    assert not feed.matches_profile(media(6, genres=("Drama",), tags=("School",)), s)
    assert not feed.matches_profile(media(7, genres=("Romance",)), spec(genre_aff={"romance": -0.9}))
    assert not feed.matches_profile(media(8), spec())  # a deck with no profile has only off-profile cards


# --- the gate and the page ---------------------------------------------------------------------------


def _gate(s, **over):
    args = dict(
        year=YEAR, hidden=lambda m: False, refused_ids=set(), excluded_ids=set(),
        title_excluded=lambda m: False, availability=lambda m: [], refused_pairs=set(),
    )
    args.update(over)
    return feed.Gate(s, **args)


def test_the_gate_refuses_what_is_excluded_by_id_title_or_source_and_what_the_spec_forbids():
    s = spec({"availability": "anywhere"})
    assert _gate(s).eligible(media(1))
    assert not _gate(s, excluded_ids={1}).eligible(media(1))
    assert not _gate(s, hidden=lambda m: True).eligible(media(1))
    assert not _gate(s, title_excluded=lambda m: True).eligible(media(1))
    held = lambda m: [{"source_id": "a", "series_key": "k", "source_name": "A"}]  # noqa: E731
    assert not _gate(s, availability=held, refused_pairs={("a", "k")}).eligible(media(1))
    assert _gate(s, availability=held, refused_pairs={("a", "other")}).eligible(media(1))
    assert not _gate(spec({"genres_avoid": ["Action"]})).eligible(media(1))


def test_only_what_my_sources_carry_is_a_filter():
    s = spec({"availability": "mine_only"})
    held = lambda m: [{"source_id": "a", "series_key": "k", "source_name": "A"}]  # noqa: E731
    assert not _gate(s).eligible(media(1))
    assert _gate(s, availability=held).eligible(media(1))


def test_a_refused_card_does_not_seed_but_a_shown_one_does():
    s = spec()
    assert _gate(s, excluded_ids={1}).seedable(media(1))
    assert not _gate(s, excluded_ids={1}, refused_ids={1}).seedable(media(1))
    assert not _gate(s).seedable(media(2, tags=("Lolicon",)))


def _scored(*rows):
    return [feed.Scored(feed.Cand(media(i), origin), sc, origin == "explore") for i, origin, sc in rows]


def test_a_page_is_the_best_cards_with_the_exploration_share_spaced_among_them():
    cards = _scored(*[(i, "fit", 10 - i) for i in range(1, 9)], *[(i, "explore", 5 - i / 10) for i in range(20, 26)])
    page = feed.select(cards, 10, 0.3)
    ids = [s.id for s in page]
    assert len(ids) == 10 and len(set(ids)) == 10
    assert sorted(i for i in ids if i >= 20) == [20, 21, 22]  # the best three explore cards
    assert [i for i in ids if i < 20] == [1, 2, 3, 4, 5, 6, 7]  # the best seven of the rest, in order
    assert ids[0] < 20 and ids[-1] < 20  # spaced, not stacked at either end
    assert all(ids[i] < 20 or ids[i + 1] < 20 for i in range(9))


def test_a_short_side_is_made_up_from_the_other():
    only_fit = feed.select(_scored(*[(i, "fit", i) for i in range(1, 6)]), 4, 0.5)
    assert [s.id for s in only_fit] == [5, 4, 3, 2]
    only_explore = feed.select(_scored(*[(i, "explore", i) for i in range(1, 6)]), 4, 0.25)
    assert len(only_explore) == 4
    assert len(feed.select(_scored((1, "fit", 1), (2, "explore", 1)), 10, 0.3)) == 2
    assert feed.select([], 10, 0.3) == []
