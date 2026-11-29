import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/core/error/app_error.dart';
import 'package:manhwamaniacs/core/utils/result.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/feed_page.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/swipe_action.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/deck_controller.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/interview_controller.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/swipe_outbox.dart';

import 'discover_fakes.dart';

/// Opens the deck the way the screen does, and lets the first page land.
Future<({ProviderContainer c, FakeDiscoverRepo repo, StreamController<bool> online, DeckController deck})> open({
  FakeDiscoverRepo? repo,
  bool online = true,
}) async {
  final env = discoverContainer(repo: repo, online: online);
  addTearDown(env.container.dispose);
  addTearDown(env.online.close);
  env.container
    ..listen(deckControllerProvider, (_, __) {})
    ..listen(swipeOutboxProvider, (_, __) {});
  await pumpEventQueue();
  return (c: env.container, repo: env.repo, online: env.online, deck: env.container.read(deckControllerProvider.notifier));
}

DeckState deckOf(ProviderContainer c) => c.read(deckControllerProvider);

List<int> ids(ProviderContainer c) => [
      for (final e in deckOf(c).queue)
        if (e is CardEntry) e.item.anilistId,
    ];

void main() {
  group('loading', () {
    test('the first page fills the deck, front card first', () async {
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf(List.generate(10, (i) => i + 1), swiped: 41))]);
      final t = await open(repo: repo);
      expect(ids(t.c), List.generate(10, (i) => i + 1));
      expect(deckOf(t.c).loading, isFalse);
      expect(deckOf(t.c).swiped, 41);
      expect(repo.feedCursors, [null]);
    });

    test('asks for the next page when four cards are left, and not before', () async {
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf(List.generate(10, (i) => i + 1), next: 'p2')), Ok(pageOf(List.generate(10, (i) => i + 11), next: 'p3'))]);
      final t = await open(repo: repo);
      for (var i = 0; i < 5; i++) {
        t.deck.swipe(SwipeAction.notInterested);
      }
      await pumpEventQueue();
      expect(deckOf(t.c).cardsLeft, 5);
      expect(repo.feedCursors, [null]);
      t.deck.swipe(SwipeAction.notInterested);
      await pumpEventQueue();
      expect(repo.feedCursors, [null, 'p2']);
      expect(deckOf(t.c).cardsLeft, 14);
      expect(ids(t.c).first, 7);
    });

    test('a title a later page repeats is not dealt twice, even after it was swiped', () async {
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf([1, 2, 3], next: 'p2')), Ok(pageOf([2, 3, 4, 1, 5], next: 'p3'))]);
      final t = await open(repo: repo);
      expect(ids(t.c), [1, 2, 3, 4, 5]);
      t.deck.swipe(SwipeAction.notInterested);
      await pumpEventQueue();
      expect(ids(t.c), [2, 3, 4, 5]);
    });

    test('a card without an AniList id is not dealt: its verdict could not be recorded', () async {
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf([0, 1, 2]))]);
      final t = await open(repo: repo);
      expect(ids(t.c), [1, 2]);
    });

    test('never two page loads at once', () async {
      final second = Completer<Result<FeedPage>>();
      final repo = FakeDiscoverRepo();
      repo.onFeed = (cursor) => cursor == null ? Future.value(Ok(pageOf([1, 2, 3, 4, 5, 6], next: 'p2'))) : second.future;
      final t = await open(repo: repo);
      for (var i = 0; i < 3; i++) {
        t.deck.swipe(SwipeAction.notInterested);
      }
      await pumpEventQueue();
      expect(repo.feedCursors, [null, 'p2']);
      // More swipes and an explicit retry while it is pending ask for nothing new.
      t.deck.swipe(SwipeAction.notInterested);
      unawaited(t.deck.retry());
      await pumpEventQueue();
      expect(repo.feedCursors, [null, 'p2']);
      expect(deckOf(t.c).loading, isTrue);
      second.complete(Ok(pageOf([7, 8], next: 'p3')));
      await pumpEventQueue();
      expect(repo.feedCursors.where((c) => c == 'p2'), hasLength(1));
      expect(deckOf(t.c).loading, isFalse);
    });

    test('an exhausted feed is never asked again', () async {
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf([1, 2], next: null))]);
      final t = await open(repo: repo);
      expect(deckOf(t.c).exhausted, isTrue);
      t.deck.swipe(SwipeAction.notInterested);
      t.deck.swipe(SwipeAction.notInterested);
      await pumpEventQueue();
      expect(repo.feedCursors, [null]);
      expect(deckOf(t.c).isEmpty, isTrue);
    });

    test('a page of titles already seen is asked past, but not for ever', () async {
      final repo = FakeDiscoverRepo();
      repo.onFeed = (cursor) async => Ok(pageOf([1, 2], next: 'again'));
      final t = await open(repo: repo);
      expect(ids(t.c), [1, 2]);
      expect(repo.feedCursors.length, lessThanOrEqualTo(5));
      expect(deckOf(t.c).loading, isFalse);
      expect(deckOf(t.c).failure, isNull);
    });

    test('the catalogue being down is carried as a reason, the cards still deal', () async {
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf([1], reason: 'AniList is slow.', next: null))]);
      final t = await open(repo: repo);
      expect(deckOf(t.c).unavailableReason, 'AniList is slow.');
      expect(ids(t.c), [1]);
    });
  });

  group('failure', () {
    test('a failed first page is an error to retry, and the retry works', () async {
      final repo = FakeDiscoverRepo(pages: [const Err(networkDown), Ok(pageOf([1, 2, 3]))]);
      final t = await open(repo: repo);
      expect(deckOf(t.c).failure, isA<NetworkError>());
      expect(deckOf(t.c).queue, isEmpty);
      expect(deckOf(t.c).isEmpty, isFalse);
      await t.deck.retry();
      expect(deckOf(t.c).failure, isNull);
      expect(ids(t.c), [1, 2, 3]);
    });

    test('a failed later page leaves the cards on screen and waits for a retry', () async {
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf([1, 2, 3, 4, 5, 6], next: 'p2')), const Err(networkDown), Ok(pageOf([7, 8], next: 'p3'))]);
      final t = await open(repo: repo);
      for (var i = 0; i < 2; i++) {
        t.deck.swipe(SwipeAction.notInterested);
      }
      await pumpEventQueue();
      expect(deckOf(t.c).failure, isNotNull);
      expect(ids(t.c), [3, 4, 5, 6]);
      // Swiping on does not hammer a failing server.
      t.deck.swipe(SwipeAction.notInterested);
      await pumpEventQueue();
      expect(repo.feedCursors, [null, 'p2']);
      await t.deck.retry();
      expect(deckOf(t.c).failure, isNull);
      expect(ids(t.c), [4, 5, 6, 7, 8]);
    });

    test('coming back online retries a page that failed for want of a connection', () async {
      final repo = FakeDiscoverRepo(pages: [const Err(networkDown), Ok(pageOf([1, 2]))]);
      final t = await open(repo: repo, online: false);
      expect(deckOf(t.c).failure, isNotNull);
      t.online.add(true);
      await pumpEventQueue();
      expect(ids(t.c), [1, 2]);
    });
  });

  group('swiping', () {
    test('the card leaves at once while the server is still thinking, and the record carries genres and tags', () async {
      final hold = Completer<Result<SwipeAck>>();
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf([1, 2, 3]))]);
      repo.onSwipe = (r, n) => hold.future;
      final t = await open(repo: repo);
      final item = t.deck.swipe(SwipeAction.startReading);
      expect(item!.anilistId, 1);
      expect(ids(t.c), [2, 3]);
      expect(deckOf(t.c).swiped, 1);
      await pumpEventQueue();
      expect(repo.swipes.single.toJson(), {'anilist_id': 1, 'action': 'start_reading', 'genres': ['Action', 'Fantasy'], 'tags': ['Regression']});
      // The deck keeps moving with the first request unanswered.
      t.deck.swipe(SwipeAction.alreadyRead);
      expect(ids(t.c), [3]);
      expect(repo.swipes, hasLength(1));
      hold.complete(const Ok(SwipeAck()));
      await pumpEventQueue();
      expect(repo.swipes.map((s) => (s.anilistId, s.action)), [(1, SwipeAction.startReading), (2, SwipeAction.alreadyRead)]);
    });

    test('a failed send is retried, in order, without a word to the reader', () async {
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf([1, 2]))]);
      repo.onSwipe = (r, n) async => n <= 2 ? const Err(networkDown) : const Ok(SwipeAck());
      final t = await open(repo: repo);
      t.deck.swipe(SwipeAction.notInterested);
      t.deck.swipe(SwipeAction.notInterested);
      await pumpEventQueue();
      expect(repo.swipes.map((s) => s.anilistId), [1, 1, 1, 2]);
      final out = t.c.read(swipeOutboxProvider);
      expect((out.pending, out.stalled, out.failureSerial), (0, false, 0));
    });

    test('three failures park the swipe, tell the reader once, and the deck never waits', () async {
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf([1, 2, 3, 4]))]);
      var failing = true;
      repo.onSwipe = (r, n) async => failing ? const Err(networkDown) : const Ok(SwipeAck());
      final t = await open(repo: repo);
      t.deck.swipe(SwipeAction.notInterested);
      await pumpEventQueue();
      var out = t.c.read(swipeOutboxProvider);
      expect((out.pending, out.stalled, out.failureSerial), (1, true, 1));
      expect(repo.swipes, hasLength(kSwipeAttempts));
      // More swipes while it is down: the deck advances, nothing new to say, the order holds.
      t.deck.swipe(SwipeAction.startReading);
      await pumpEventQueue();
      expect(ids(t.c), [3, 4]);
      out = t.c.read(swipeOutboxProvider);
      expect(out.failureSerial, 1);
      expect(repo.swipes.every((s) => s.anilistId == 1), isTrue);
      // The server comes back: the parked ones go out, first first.
      failing = false;
      t.c.read(swipeOutboxProvider.notifier).flush();
      await pumpEventQueue();
      expect(repo.swipes.map((s) => s.anilistId).skip(kSwipeAttempts * 2), [1, 2]);
      out = t.c.read(swipeOutboxProvider);
      expect((out.pending, out.stalled), (0, false));
    });

    test('a swipe the server refuses for good is dropped, tells the reader, and does not block the next', () async {
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf([1, 2]))]);
      repo.onSwipe = (r, n) async => r.anilistId == 1 ? const Err(ApiError(statusCode: 422, code: 'invalid', message: 'no')) : const Ok(SwipeAck());
      final t = await open(repo: repo);
      t.deck.swipe(SwipeAction.notInterested);
      t.deck.swipe(SwipeAction.notInterested);
      await pumpEventQueue();
      expect(repo.swipes.map((s) => s.anilistId), [1, 2]);
      final out = t.c.read(swipeOutboxProvider);
      expect((out.pending, out.failureSerial), (0, 1));
    });

    test('a server error is retried, not dropped', () async {
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf([1]))]);
      repo.onSwipe = (r, n) async => n == 1 ? const Err(ApiError(statusCode: 503, code: 'x', message: 'busy')) : const Ok(SwipeAck());
      final t = await open(repo: repo);
      t.deck.swipe(SwipeAction.notInterested);
      await pumpEventQueue();
      expect(repo.swipes, hasLength(2));
      expect(t.c.read(swipeOutboxProvider).failureSerial, 0);
    });

    test('offline, swipes wait without a failed attempt, and go out in order when the network returns', () async {
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf([1, 2, 3]))]);
      final t = await open(repo: repo, online: false);
      // The page itself came from the fake; only the network flag is down.
      expect(ids(t.c), [1, 2, 3]);
      t.deck.swipe(SwipeAction.notInterested);
      t.deck.swipe(SwipeAction.startReading);
      await pumpEventQueue();
      expect(repo.swipes, isEmpty);
      expect(t.c.read(swipeOutboxProvider).pending, 2);
      t.online.add(true);
      await pumpEventQueue();
      expect(repo.swipes.map((s) => s.anilistId), [1, 2]);
      expect(t.c.read(swipeOutboxProvider).pending, 0);
    });

    test('swipe does nothing when the top is not a card', () async {
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf([1], question: singleQuestion('pacing')))]);
      final t = await open(repo: repo);
      expect(t.deck.swipe(SwipeAction.notInterested), isNotNull);
      expect(deckOf(t.c).top, isA<QuestionEntry>());
      expect(t.deck.swipe(SwipeAction.notInterested), isNull);
      expect(deckOf(t.c).queue, hasLength(1));
    });
  });

  group('undo', () {
    test('puts the last card back on top and tells the server once the swipe has landed', () async {
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf([1, 2, 3]))]);
      final t = await open(repo: repo);
      t.deck.swipe(SwipeAction.notInterested);
      await pumpEventQueue();
      expect(deckOf(t.c).canUndo, isTrue);
      final back = t.deck.undo();
      expect(back!.anilistId, 1);
      expect(ids(t.c), [1, 2, 3]);
      expect(deckOf(t.c).swiped, 0);
      await pumpEventQueue();
      expect(repo.swipes, hasLength(1));
      expect(repo.undos, [1]);
    });

    test('one level only', () async {
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf([1, 2, 3]))]);
      final t = await open(repo: repo);
      t.deck.swipe(SwipeAction.notInterested);
      t.deck.swipe(SwipeAction.notInterested);
      expect(t.deck.undo()!.anilistId, 2);
      expect(deckOf(t.c).canUndo, isFalse);
      expect(t.deck.undo(), isNull);
      await pumpEventQueue();
      expect(ids(t.c), [2, 3]);
      // The second swipe had not left yet, so taking it back cancelled it: only the first was sent.
      expect(repo.swipes.map((s) => s.anilistId), [1]);
      expect(repo.undos, isEmpty);
    });

    test('an undo of a swipe that never left cancels both: the server hears of neither', () async {
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf([1, 2]))]);
      final t = await open(repo: repo, online: false);
      t.deck.swipe(SwipeAction.startReading);
      t.deck.undo();
      t.online.add(true);
      await pumpEventQueue();
      expect(repo.swipes, isEmpty);
      expect(repo.undos, isEmpty);
      expect(t.c.read(swipeOutboxProvider).pending, 0);
      expect(ids(t.c), [1, 2]);
    });

    test('an undo that fails is retried like a swipe', () async {
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf([1, 2]))]);
      repo.onUndo = (id, n) async => n == 1 ? const Err(networkDown) : const Ok(SwipeAck());
      final t = await open(repo: repo);
      t.deck.swipe(SwipeAction.notInterested);
      await pumpEventQueue();
      t.deck.undo();
      await pumpEventQueue();
      expect(repo.undos, [1, 1]);
    });
  });

  group('follow-up questions', () {
    test('a question comes in after the cards of its page, once', () async {
      final q = singleQuestion('pacing');
      final repo = FakeDiscoverRepo(pages: [Ok(pageOf([1, 2], question: q, next: 'p2')), Ok(pageOf([3, 4, 5, 6, 7, 8], question: q, next: 'p3'))]);
      final t = await open(repo: repo);
      expect([for (final e in deckOf(t.c).queue) e.key], ['a1', 'a2', 'qpacing', 'a3', 'a4', 'a5', 'a6', 'a7', 'a8']);
    });

    test('answering a question takes it out of the deck and sends the answer; skipping sends the skip', () async {
      final pacing = singleQuestion('pacing'), mood = singleQuestion('mood');
      final repo = FakeDiscoverRepo(interviewState: interviewOf([pacing, mood]), pages: [Ok(pageOf([1], question: pacing, next: null))]);
      final t = await open(repo: repo);
      // The interview loads with the screen; wait for it as the screen's own watch would.
      t.c.listen(interviewControllerProvider, (_, __) {});
      await pumpEventQueue();
      t.deck.swipe(SwipeAction.notInterested);
      expect(deckOf(t.c).top, isA<QuestionEntry>());
      t.deck.answerQuestion(pacing, 'a');
      await pumpEventQueue();
      expect(deckOf(t.c).queue, isEmpty);
      expect(repo.saves.last.answers, {'pacing': 'a'});
      t.deck.skipQuestion(mood);
      await pumpEventQueue();
      expect(repo.saves.last.skipped, {'mood'});
    });

    test('a question already answered this visit is not slotted in again', () async {
      final q = singleQuestion('pacing');
      final repo = FakeDiscoverRepo(interviewState: interviewOf([q]), pages: [Ok(pageOf([1, 2, 3, 4, 5, 6], question: q, next: 'p2')), Ok(pageOf([7, 8], question: q, next: null))]);
      final t = await open(repo: repo);
      t.c.listen(interviewControllerProvider, (_, __) {});
      await pumpEventQueue();
      for (var i = 0; i < 6; i++) {
        t.deck.swipe(SwipeAction.notInterested);
      }
      t.deck.answerQuestion(q, 'b');
      await pumpEventQueue();
      expect([for (final e in deckOf(t.c).queue) e.key], ['a7', 'a8']);
    });
  });
}
