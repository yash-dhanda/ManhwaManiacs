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
import 'package:manhwamaniacs/skins/glass/prefs.dart' show GlassMotionPrefs, glassMotionPrefsProvider;
import 'package:manhwamaniacs/skins/glass/primitives/chip.dart';
import 'package:manhwamaniacs/skins/glass/primitives/toast.dart';
import 'package:manhwamaniacs/skins/glass/screens/discover_for_me/discover_for_me_screen.dart';

import '../../../features/discover_for_me/discover_fakes.dart';
import '../../../screenshots/support/shot_harness.dart' show loadAppFonts;
import '../primitives/support.dart' show pumpFor;
import '../shell/shell_rig.dart';

typedef _Rig = ({FakeDiscoverRepo repo, List<String> followed, ShellRig shell});

Future<_Rig> _pump(
  WidgetTester t, {
  FakeDiscoverRepo? repo,
  bool online = true,
  bool reduced = false,
  String start = '/discover/for-me',
}) async {
  final fake = repo ?? FakeDiscoverRepo(interviewState: startedInterview(), pages: [Ok(FeedPageBuilder.cards([1, 2, 3], on: {1: [asuraSource]}))]);
  final followed = <String>[];
  final shell = await pumpGlassShell(
    t,
    start: start,
    settle: false,
    extra: [
      discoverForMeRepositoryProvider.overrideWithValue(fake),
      deviceOnlineProvider.overrideWith((ref) => Stream.value(online)),
      swipeRetryDelayProvider.overrideWithValue((_) => Duration.zero),
      updatesProvider.overrideWith(() => RecordingUpdates(followed)),
      if (reduced) glassMotionPrefsProvider.overrideWith((ref) => const GlassMotionPrefs(reduced: true)),
    ],
  );
  await pumpFor(t, 800);
  return (repo: fake, followed: followed, shell: shell);
}

Finder _verdict(String label) => find.bySemanticsLabel(label).first;

/// The card being judged: only the top card speaks to a screen reader, under its title.
Finder _top(String title) => find.bySemanticsLabel(RegExp('^$title\\.'));

Finder _in(int id, String text) => find.descendant(of: find.byKey(ValueKey('deck-card-$id')), matching: find.text(text));

void _test(String name, Future<void> Function(WidgetTester t) body) => testWidgets(name, (t) async {
      final h = t.ensureSemantics();
      await body(t);
      h.dispose();
    });

void main() {
  setUpAll(loadAppFonts);

  _test('the deck shows the first card: title, kind, stats, genres, tags and where it can be read', (t) async {
    await _pump(t);
    expect(find.byType(GlassDiscoverForMeScreen), findsOneWidget);
    expect(_top('Title 1'), findsOneWidget);
    expect(_in(1, 'Title 1'), findsOneWidget);
    expect(_in(1, 'Manhwa · Korea · Ongoing'), findsOneWidget);
    expect(_in(1, '★ 8.1 · 101 ch'), findsOneWidget);
    for (final chip in ['Action', 'Fantasy', 'Regression']) {
      expect(find.descendant(of: find.byKey(const ValueKey('deck-card-1')), matching: find.byWidgetPredicate((w) => w is GlassChip && w.label == chip)), findsOneWidget, reason: chip);
    }
    expect(_in(1, 'On AsuraScans'), findsOneWidget);
    for (final label in ['Not interested', 'Already read', 'Start reading', 'Undo']) {
      expect(find.bySemanticsLabel(label), findsWidgets, reason: label);
    }
  });

  _test('Reduce Motion: a button swipe is a fade and the next card is there at once', (t) async {
    final rig = await _pump(t, reduced: true);
    await t.tap(_verdict('Not interested'));
    await pumpFor(t, 150);
    expect(_top('Title 1'), findsNothing);
    expect(_top('Title 2'), findsOneWidget);
    await pumpFor(t, 400);
    expect(find.byKey(const ValueKey('deck-card-1')), findsNothing);
    expect(rig.repo.swipes, hasLength(1));
  });

  _test('a title none of the sources carry says so', (t) async {
    await _pump(t, repo: FakeDiscoverRepo(interviewState: startedInterview(), pages: [Ok(FeedPageBuilder.cards([5]))]));
    expect(_in(5, 'Not on your sources'), findsOneWidget);
  });

  _test('a button swipe advances the deck and sends the verdict with genres and tags', (t) async {
    final rig = await _pump(t);
    await t.tap(_verdict('Not interested'));
    await pumpFor(t, 600);
    expect(_top('Title 1'), findsNothing);
    expect(_top('Title 2'), findsOneWidget);
    expect(rig.repo.swipes.single.toJson(), {'anilist_id': 1, 'action': 'not_interested', 'genres': ['Action', 'Fantasy'], 'tags': ['Regression']});
    await t.tap(_verdict('Already read'));
    await pumpFor(t, 600);
    expect(_top('Title 3'), findsOneWidget);
    expect(rig.repo.swipes.last.action, SwipeAction.alreadyRead);
  });

  _test('dragging the card past the threshold is a verdict too, and a short drag is not', (t) async {
    final rig = await _pump(t);
    await t.drag(find.byKey(const ValueKey('deck-card-1')), const Offset(-50, 0));
    await pumpFor(t, 600);
    expect(_top('Title 1'), findsOneWidget);
    expect(rig.repo.swipes, isEmpty);
    await t.drag(find.byKey(const ValueKey('deck-card-1')), const Offset(-250, 0));
    await pumpFor(t, 600);
    expect(_top('Title 2'), findsOneWidget);
    expect(rig.repo.swipes.single.action, SwipeAction.notInterested);
  });

  _test('the stamp shows as the card is dragged', (t) async {
    await _pump(t);
    final g = await t.startGesture(t.getCenter(find.byKey(const ValueKey('deck-card-1'))));
    await g.moveBy(const Offset(160, 0));
    await t.pump();
    expect(find.text('START'), findsOneWidget);
    await g.moveBy(const Offset(-320, 0));
    await t.pump();
    expect(find.text('PASS'), findsOneWidget);
    await g.up();
    await pumpFor(t, 600);
  });

  _test('right on a title of the reader\'s sources follows it and opens its series page', (t) async {
    final rig = await _pump(t);
    await t.tap(_verdict('Start reading'));
    await pumpFor(t, 800);
    expect(rig.repo.swipes.single.action, SwipeAction.startReading);
    expect(rig.followed, ['asura/k1']);
    expect(rig.shell.at, '/sources/asura/series/k1');
  });

  _test('right on a title no source carries keeps the deck moving, saves it, and offers a search', (t) async {
    final rig = await _pump(t);
    await t.tap(_verdict('Not interested'));
    await pumpFor(t, 600);
    await t.tap(_verdict('Start reading'));
    await pumpFor(t, 600);
    expect(rig.followed, isEmpty);
    expect(rig.repo.swipes.last.action, SwipeAction.startReading);
    expect(find.text('Not on your sources yet — saved'), findsOneWidget);
    expect(_top('Title 3'), findsOneWidget);
    // The dock also carries a "Search" label, so take the toast's own action.
    await t.tap(find.descendant(of: find.byType(GlassToastView), matching: find.text('Search')));
    await pumpFor(t, 800);
    expect(rig.shell.at, '/search');
  });

  _test('Undo brings the card back and tells the server', (t) async {
    final rig = await _pump(t);
    await t.tap(_verdict('Not interested'));
    await pumpFor(t, 600);
    await t.tap(_verdict('Undo'));
    await pumpFor(t, 600);
    expect(_top('Title 1'), findsOneWidget);
    expect(rig.repo.undos, [1]);
  });

  _test('a follow-up question is dealt as a card and answered with a tap', (t) async {
    final rig = await _pump(t, repo: FakeDiscoverRepo(interviewState: startedInterview(), pages: [Ok(FeedPageBuilder.cards([1], question: singleQuestion('mood')))]));
    await t.tap(_verdict('Not interested'));
    await pumpFor(t, 600);
    expect(find.text('A quick one'), findsOneWidget);
    expect(find.text('Question mood?'), findsOneWidget);
    await t.tap(find.text('Option b'));
    await pumpFor(t, 600);
    expect(rig.repo.saves.last.answers, {'pacing': 'a', 'mood': 'b'});
    expect(find.text('A quick one'), findsNothing);
  });

  _test('a swipe that cannot be saved says so once, quietly, and the deck is unharmed', (t) async {
    final repo = FakeDiscoverRepo(interviewState: startedInterview(), pages: [Ok(FeedPageBuilder.cards([1, 2, 3]))]);
    repo.onSwipe = (r, n) async => const Err(networkDown);
    await _pump(t, repo: repo);
    await t.tap(_verdict('Not interested'));
    await pumpFor(t, 800);
    expect(find.text("Some swipes haven't saved yet. We'll keep trying."), findsOneWidget);
    expect(_top('Title 2'), findsOneWidget);
  });

  group('first time and the interview', () {
    _test('with nothing answered the interview is offered first, and the deck is as easy to choose', (t) async {
      await _pump(t, repo: FakeDiscoverRepo(interviewState: freshInterview(), pages: [Ok(FeedPageBuilder.cards([1, 2]))]));
      expect(find.text('Start the interview'), findsOneWidget);
      expect(find.text('Start with the deck instead'), findsOneWidget);
      expect(_top('Title 1'), findsNothing);
      expect(t.getSize(find.text('Start the interview')).height, t.getSize(find.text('Start with the deck instead')).height);
      await t.tap(find.text('Start with the deck instead'));
      await pumpFor(t, 600);
      expect(_top('Title 1'), findsOneWidget);
    });

    _test('every kind of question can be answered; Skip is on each; the cap holds', (t) async {
      final rig = await _pump(t, repo: FakeDiscoverRepo(interviewState: freshInterview(), pages: [Ok(FeedPageBuilder.cards([1]))]));
      await t.tap(find.text('Start the interview'));
      await pumpFor(t, 600);
      expect(find.text('Question pacing?'), findsOneWidget);
      expect(find.text('Skip'), findsOneWidget);
      expect(find.text('The first'), findsOneWidget);
      await t.tap(find.text('Option b'));
      await pumpFor(t, 600);
      expect(rig.repo.saves.last.answers, {'pacing': 'b'});
      expect(find.text('Choose up to 2'), findsOneWidget);
      await t.tap(find.text('X'));
      await t.tap(find.text('Y'));
      await t.pump();
      await t.tap(find.text('Z'));
      await t.pump();
      await t.tap(find.text('Next'));
      await pumpFor(t, 600);
      expect(rig.repo.saves.last.answers['genres'], ['x', 'y']);
      expect(find.text('Lots'), findsOneWidget);
      await t.tap(find.text('4'));
      await t.pump();
      await t.tap(find.text('Next'));
      await pumpFor(t, 600);
      expect(rig.repo.saves.last.answers['violence'], 4);
      await t.enterText(find.byType(EditableText), 'Solo Leveling, Tower of God');
      await t.pump();
      await t.tap(find.text('Next'));
      await pumpFor(t, 600);
      expect(rig.repo.saves.last.answers['favourites'], 'Solo Leveling, Tower of God');
      expect(find.text("That's everything"), findsOneWidget);
      await t.tap(find.text('Back to the deck'));
      await pumpFor(t, 600);
      expect(_top('Title 1'), findsOneWidget);
    });

    _test('Refine resumes at the next question, shows the progress, and Skip for now returns to the deck', (t) async {
      final rig = await _pump(t);
      await t.tap(find.bySemanticsLabel('Refine').first);
      await pumpFor(t, 600);
      expect(find.text('Choose up to 2'), findsOneWidget);
      expect(find.text('1 of 4'), findsOneWidget);
      await t.tap(find.text('Skip'));
      await pumpFor(t, 600);
      expect(rig.repo.saves.last.skipped, {'genres'});
      await t.tap(find.text('Skip for now'));
      await pumpFor(t, 600);
      expect(_top('Title 1'), findsOneWidget);
    });
  });

  group('states', () {
    _test('the first page failing for want of a network is a calm offline notice, and Try again deals', (t) async {
      final repo = FakeDiscoverRepo(interviewState: startedInterview(), pages: [const Err(networkDown), Ok(FeedPageBuilder.cards([7]))]);
      await _pump(t, repo: repo);
      expect(find.text("You're offline"), findsOneWidget);
      await t.tap(find.text('Try again'));
      await pumpFor(t, 600);
      expect(_top('Title 7'), findsOneWidget);
    });

    _test('a server failure is an error with a retry', (t) async {
      final repo = FakeDiscoverRepo(interviewState: startedInterview(), pages: [const Err(UnknownError(message: 'boom')), Ok(FeedPageBuilder.cards([7]))]);
      await _pump(t, repo: repo);
      expect(find.text("Couldn't deal the deck"), findsOneWidget);
      await t.tap(find.text('Try again'));
      await pumpFor(t, 600);
      expect(_top('Title 7'), findsOneWidget);
    });

    _test('a feed with nothing in it is an empty state that offers Refine', (t) async {
      await _pump(t, repo: FakeDiscoverRepo(interviewState: startedInterview(), pages: [Ok(FeedPageBuilder.cards([], next: null))]));
      expect(find.text("You've seen everything"), findsOneWidget);
      expect(find.text('Refine'), findsWidgets);
    });

    _test('the interview failing to load does not stand in the way of the deck', (t) async {
      final repo = FakeDiscoverRepo(pages: [Ok(FeedPageBuilder.cards([1]))])..interviewError = networkDown;
      await _pump(t, repo: repo);
      expect(_top('Title 1'), findsOneWidget);
    });
  });

  group('entry points', () {
    _test('For you carries a prominent Discover for me entry that opens the deck', (t) async {
      final rig = await _pump(t, start: '/library/recommendations');
      expect(find.byKey(const ValueKey('discover-for-me-entry')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('discover-for-me-entry')));
      await pumpFor(t, 1000);
      expect(rig.shell.at, '/discover/for-me');
      expect(_top('Title 1'), findsOneWidget);
    });

    _test('Search\'s idle state leads with the same entry', (t) async {
      final rig = await _pump(t, start: '/search');
      expect(find.byKey(const ValueKey('discover-for-me-entry')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('discover-for-me-entry')));
      await pumpFor(t, 1000);
      expect(rig.shell.at, '/discover/for-me');
      expect(_top('Title 1'), findsOneWidget);
    });
  });
}
