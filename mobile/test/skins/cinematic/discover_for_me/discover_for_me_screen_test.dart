import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/core/error/app_error.dart';
import 'package:manhwamaniacs/core/utils/result.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/swipe_action.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/discover_for_me_providers.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/swipe_outbox.dart';
import 'package:manhwamaniacs/features/library/providers/device_online_provider.dart';
import 'package:manhwamaniacs/features/updates/providers/updates_provider.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/discover_for_me/discover_for_me_screen.dart';

import '../../../features/discover_for_me/discover_fakes.dart';
import '../discover/harness.dart';

typedef _Rig = ({FakeDiscoverRepo repo, List<String> followed});

Future<_Rig> _pump(
  WidgetTester t, {
  FakeDiscoverRepo? repo,
  bool reduced = false,
  bool online = true,
  Size size = const Size(390, 844),
}) async {
  final fake = repo ??
      FakeDiscoverRepo(
        interviewState: startedInterview(),
        pages: [
          Ok(FeedPageBuilder.cards([1, 2, 3], on: {1: [asuraSource]})),
        ],
      );
  final followed = <String>[];
  await pumpScreen(
    t,
    const DiscoverForMeScreen(),
    size: size,
    reduced: reduced,
    extra: [
      discoverForMeRepositoryProvider.overrideWithValue(fake),
      deviceOnlineProvider.overrideWith((ref) => Stream.value(online)),
      swipeRetryDelayProvider.overrideWithValue((_) => Duration.zero),
      updatesProvider.overrideWith(() => RecordingUpdates(followed)),
    ],
  );
  await settle(t, 800);
  return (repo: fake, followed: followed);
}

Finder _verdict(String label) => find.bySemanticsLabel(label).first;

/// The card being judged: only the top card speaks to a screen reader, under its title.
Finder _top(String title) => find.bySemanticsLabel(RegExp('^$title\\.'));

/// [text] on card [id]; the cards behind are built too, and carry the same kind of words.
Finder _in(int id, String text) => find.descendant(of: find.byKey(ValueKey('deck-card-$id')), matching: find.text(text));

Finder _card(int id) => find.byKey(ValueKey('deck-card-$id'));

/// A test with semantics on, as the deck's own cards are found by what a screen reader hears.
void _test(String name, Future<void> Function(WidgetTester t) body) => testWidgets(name, (t) async {
      final h = t.ensureSemantics();
      await body(t);
      h.dispose();
    });

void main() {
  _test('the deck shows the first card: its title, kind, stats, why line, genres and where it can be read', (t) async {
    await _pump(t, repo: FakeDiscoverRepo(interviewState: startedInterview(), pages: [Ok(FeedPageBuilder.cards([1, 2], on: {1: [asuraSource]}, why: 'Slow and political.'))]));
    expect(_top('Title 1'), findsOneWidget);
    expect(_in(1, 'MANHWA · KOREA · ONGOING'), findsOneWidget);
    expect(_in(1, '★ 8.1 · 101 CH'), findsOneWidget);
    expect(_in(1, 'Slow and political.'), findsOneWidget);
    expect(_in(1, 'ACTION'), findsOneWidget);
    expect(_in(1, 'REGRESSION'), findsOneWidget);
    expect(_in(1, 'ON ASURASCANS'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^Title 1\. Manhwa')), findsOneWidget);
    for (final label in ['Not interested', 'Already read', 'Start reading', 'Undo', 'Refine']) {
      expect(find.bySemanticsLabel(label), findsWidgets, reason: label);
    }
  });

  _test('a title none of the sources carry says so', (t) async {
    await _pump(t, repo: FakeDiscoverRepo(interviewState: startedInterview(), pages: [Ok(FeedPageBuilder.cards([5]))]));
    expect(_in(5, 'NOT ON YOUR SOURCES'), findsOneWidget);
  });

  _test('a button swipe advances the deck and sends the verdict with genres and tags', (t) async {
    final rig = await _pump(t);
    await t.tap(_verdict('Not interested'));
    await settle(t);
    expect(_top('Title 1'), findsNothing);
    expect(_top('Title 2'), findsOneWidget);
    expect(rig.repo.swipes.single.toJson(), {'anilist_id': 1, 'action': 'not_interested', 'genres': ['Action', 'Fantasy'], 'tags': ['Regression']});
    await t.tap(_verdict('Already read'));
    await settle(t);
    expect(_top('Title 3'), findsOneWidget);
    expect(rig.repo.swipes.last.action, SwipeAction.alreadyRead);
  });

  _test('dragging the card past the threshold is a verdict too, and a short drag is not', (t) async {
    final rig = await _pump(t);
    await t.drag(_card(1), const Offset(-60, 0));
    await settle(t);
    expect(_top('Title 1'), findsOneWidget);
    expect(rig.repo.swipes, isEmpty);
    await t.drag(_card(1), const Offset(-250, 0));
    await settle(t);
    expect(_top('Title 2'), findsOneWidget);
    expect(rig.repo.swipes.single.action, SwipeAction.notInterested);
  });

  _test('the stamp shows as the card is dragged', (t) async {
    await _pump(t);
    final g = await t.startGesture(t.getCenter(_card(1)));
    await g.moveBy(const Offset(160, 0));
    await t.pump();
    expect(find.text('START'), findsOneWidget);
    await g.moveBy(const Offset(-320, 0));
    await t.pump();
    expect(find.text('PASS'), findsOneWidget);
    await g.up();
    await settle(t);
  });

  _test('right on a title of the reader\'s sources follows it and opens its series page', (t) async {
    final rig = await _pump(t);
    await t.tap(_verdict('Start reading'));
    await settle(t);
    expect(rig.repo.swipes.single.action, SwipeAction.startReading);
    expect(rig.followed, ['asura/k1']);
    expect(find.text('at /sources/asura/series/k1'), findsOneWidget);
  });

  _test('right on a title no source carries keeps the deck moving, saves it, and offers a search', (t) async {
    final rig = await _pump(t);
    await t.tap(_verdict('Not interested'));
    await settle(t);
    expect(_top('Title 2'), findsOneWidget);
    await t.tap(_verdict('Start reading'));
    await settle(t);
    expect(rig.followed, isEmpty);
    expect(rig.repo.swipes.last.action, SwipeAction.startReading);
    expect(find.text('Not on your sources yet — saved'), findsOneWidget);
    expect(_top('Title 3'), findsOneWidget);
    await t.tap(find.text('Search'));
    await settle(t);
    expect(find.textContaining('at /search?q=Title'), findsOneWidget);
  });

  _test('Undo brings the card back and tells the server', (t) async {
    final rig = await _pump(t);
    expect(t.widget<Semantics>(find.bySemanticsLabel('Undo').first).properties.enabled, isNot(true));
    await t.tap(_verdict('Not interested'));
    await settle(t);
    await t.tap(_verdict('Undo'));
    await settle(t);
    expect(_top('Title 1'), findsOneWidget);
    await t.pump(const Duration(milliseconds: 50));
    expect(rig.repo.undos, [1]);
  });

  _test('Reduce Motion: a button swipe is a fade and the next card is there at once', (t) async {
    final rig = await _pump(t, reduced: true);
    await t.tap(_verdict('Not interested'));
    await t.pump(const Duration(milliseconds: 200));
    expect(_top('Title 1'), findsNothing);
    expect(_top('Title 2'), findsOneWidget);
    expect(rig.repo.swipes, hasLength(1));
  });

  _test('a follow-up question is dealt as a card, answered with a tap, and saved', (t) async {
    final rig = await _pump(t, repo: FakeDiscoverRepo(interviewState: startedInterview(), pages: [Ok(FeedPageBuilder.cards([1], question: singleQuestion('mood')))]));
    await t.tap(_verdict('Not interested'));
    await settle(t);
    expect(find.text('A QUICK ONE'), findsOneWidget);
    expect(find.text('Question mood?'), findsOneWidget);
    expect(find.text('Option b'), findsOneWidget);
    // The three verdict buttons wait while a question is on top.
    expect(rig.repo.swipes, hasLength(1));
    await t.tap(find.text('Option b'));
    await settle(t);
    expect(rig.repo.saves.last.answers, {'pacing': 'a', 'mood': 'b'});
    expect(find.text('A QUICK ONE'), findsNothing);
  });

  _test('a swipe that cannot be saved says so once, quietly, and the deck is unharmed', (t) async {
    final repo = FakeDiscoverRepo(interviewState: startedInterview(), pages: [Ok(FeedPageBuilder.cards([1, 2, 3]))]);
    repo.onSwipe = (r, n) async => const Err(networkDown);
    await _pump(t, repo: repo);
    await t.tap(_verdict('Not interested'));
    await settle(t);
    expect(find.text("Some swipes haven't saved yet. We'll keep trying."), findsOneWidget);
    expect(_top('Title 2'), findsOneWidget);
  });

  group('first time and the interview', () {
    _test('with nothing answered the interview is offered first, and the deck is as easy to choose', (t) async {
      await _pump(t, repo: FakeDiscoverRepo(interviewState: freshInterview(), pages: [Ok(FeedPageBuilder.cards([1, 2]))]));
      expect(find.text('Start the interview'), findsOneWidget);
      expect(find.text('Start with the deck instead'), findsOneWidget);
      expect(_top('Title 1'), findsNothing);
      final interview = t.getSize(find.text('Start the interview'));
      expect(interview.height, t.getSize(find.text('Start with the deck instead')).height);
      await t.tap(find.text('Start with the deck instead'));
      await settle(t);
      expect(_top('Title 1'), findsOneWidget);
      expect(find.text('Start the interview'), findsNothing);
    });

    _test('a reader who has begun goes straight to the deck, and Refine resumes at the next question', (t) async {
      await _pump(t);
      expect(find.text('Start the interview'), findsNothing);
      expect(_top('Title 1'), findsOneWidget);
      await t.tap(find.text('Refine'));
      await settle(t);
      expect(find.text('Pick up to 2'), findsOneWidget);
      expect(find.text('THE INTERVIEW · 1 OF 4'), findsOneWidget);
      expect(find.text('Skip for now'), findsOneWidget);
      await t.tap(find.text('Skip for now'));
      await settle(t);
      expect(_top('Title 1'), findsOneWidget);
    });

    _test('every kind of question can be answered; Skip is on each; the cap holds', (t) async {
      final rig = await _pump(t, repo: FakeDiscoverRepo(interviewState: freshInterview(), pages: [Ok(FeedPageBuilder.cards([1]))]));
      await t.tap(find.text('Start the interview'));
      await settle(t);
      // single: the tap answers and moves on.
      expect(find.text('Question pacing?'), findsOneWidget);
      expect(find.text('Skip'), findsOneWidget);
      expect(find.text('The first'), findsOneWidget);
      await t.tap(find.text('Option b'));
      await settle(t);
      expect(rig.repo.saves.last.answers, {'pacing': 'b'});
      // multi, capped at two: the third chip is closed.
      expect(find.text('Pick up to 2'), findsOneWidget);
      expect(find.text('Choose up to 2'), findsOneWidget);
      await t.tap(find.text('X'));
      await t.tap(find.text('Y'));
      await t.pump();
      await t.tap(find.text('Z'));
      await t.pump();
      await t.tap(find.text('Next'));
      await settle(t);
      expect(rig.repo.saves.last.answers['genres'], ['x', 'y']);
      // scale.
      expect(find.text('How much?'), findsOneWidget);
      expect(find.text('Rarely'), findsOneWidget);
      expect(find.text('Lots'), findsOneWidget);
      await t.tap(find.text('4'));
      await t.pump();
      await t.tap(find.text('Next'));
      await settle(t);
      expect(rig.repo.saves.last.answers['violence'], 4);
      // text: Next waits for a title.
      expect(find.text('Name some favourites'), findsOneWidget);
      await t.enterText(find.byType(EditableText), 'Solo Leveling, Tower of God');
      await t.pump();
      await t.tap(find.text('Next'));
      await settle(t);
      expect(rig.repo.saves.last.answers['favourites'], 'Solo Leveling, Tower of God');
      expect(find.textContaining('The deck deals from your answers now'), findsOneWidget);
      await t.tap(find.text('Back to the deck'));
      await settle(t);
      expect(_top('Title 1'), findsOneWidget);
    });

    _test('Skip moves on and is saved as a skip; Back returns to the earlier question with its answer', (t) async {
      final rig = await _pump(t, repo: FakeDiscoverRepo(interviewState: freshInterview(), pages: [Ok(FeedPageBuilder.cards([1]))]));
      await t.tap(find.text('Start the interview'));
      await settle(t);
      await t.tap(find.text('Skip'));
      await settle(t);
      expect(rig.repo.saves.last.skipped, {'pacing'});
      expect(find.text('Pick up to 2'), findsOneWidget);
      await t.tap(find.text('Back'));
      await settle(t);
      expect(find.text('Question pacing?'), findsOneWidget);
    });

    _test('the text answer refuses more titles than the question allows', (t) async {
      await _pump(t, repo: FakeDiscoverRepo(interviewState: interviewOf([textQuestion('favourites')]), pages: [Ok(FeedPageBuilder.cards([1]))]));
      await t.tap(find.text('Start the interview'));
      await settle(t);
      await t.enterText(find.byType(EditableText), 'a, b, c, d, e, f');
      await t.pump();
      expect(find.textContaining('That is more than 5 titles.'), findsOneWidget);
    });
  });

  group('states', () {
    _test('the first page failing for want of a network is a calm offline notice, and Try again deals', (t) async {
      final repo = FakeDiscoverRepo(interviewState: startedInterview(), pages: [const Err(networkDown), Ok(FeedPageBuilder.cards([7]))]);
      await _pump(t, repo: repo);
      expect(find.text('OFFLINE EDITION'), findsOneWidget);
      expect(find.textContaining('The deck needs a connection'), findsOneWidget);
      await t.tap(find.text('Try again'));
      await settle(t);
      expect(_top('Title 7'), findsOneWidget);
    });

    _test('a server failure is a correction with a retry', (t) async {
      final repo = FakeDiscoverRepo(interviewState: startedInterview(), pages: [const Err(UnknownError(message: 'boom')), Ok(FeedPageBuilder.cards([7]))]);
      await _pump(t, repo: repo);
      expect(find.text('CORRECTION'), findsOneWidget);
      await t.tap(find.text('Try again'));
      await settle(t);
      expect(_top('Title 7'), findsOneWidget);
    });

    _test('a feed with nothing in it is an empty notice that offers Refine', (t) async {
      await _pump(t, repo: FakeDiscoverRepo(interviewState: startedInterview(), pages: [Ok(FeedPageBuilder.cards([], next: null))]));
      expect(find.text('END OF THE STACK'), findsOneWidget);
      expect(find.textContaining('Refine your answers to widen the picks'), findsOneWidget);
      expect(find.text('Refine'), findsWidgets);
    });

    _test('the interview failing to load does not stand in the way of the deck', (t) async {
      final repo = FakeDiscoverRepo(pages: [Ok(FeedPageBuilder.cards([1]))])..interviewError = networkDown;
      await _pump(t, repo: repo);
      expect(_top('Title 1'), findsOneWidget);
    });

    _test('the header names the screen and carries a menu with How this works', (t) async {
      await _pump(t);
      expect(find.text('Discover for me'), findsOneWidget);
      await t.tap(find.bySemanticsLabel('More options').first);
      await settle(t);
      await t.tap(find.text('How this works'));
      await settle(t);
      expect(find.textContaining('Swipe a card left to pass'), findsOneWidget);
    });
  });
}
