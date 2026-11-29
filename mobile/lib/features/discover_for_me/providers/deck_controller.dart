import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/core/error/app_error.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/feed_page.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/question.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/swipe_action.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/discover_for_me_providers.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/interview_controller.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/swipe_outbox.dart';
import 'package:manhwamaniacs/features/library/models/world_item.dart';
import 'package:manhwamaniacs/features/library/providers/device_online_provider.dart';

/// The next page is asked for when this few cards are left, so a reader swiping at speed meets no gap.
const int kPrefetchAt = 4;

/// Pages in a row that may add nothing new (every title already seen) before the deck stops
/// asking and offers a retry instead of looping on a feed that keeps repeating itself.
const int _kMaxEmptyPages = 3;

/// One thing in the queue: a title to judge, or a follow-up question.
sealed class DeckEntry {
  const DeckEntry();

  /// Stable across rebuilds and unique in the queue.
  String get key;
}

final class CardEntry extends DeckEntry {
  const CardEntry(this.item);
  final WorldItem item;

  @override
  String get key => 'a${item.anilistId}';
}

final class QuestionEntry extends DeckEntry {
  const QuestionEntry(this.question);
  final Question question;

  @override
  String get key => 'q${question.id}';
}

/// The swipe Undo takes back.
@immutable
class LastSwipe {
  const LastSwipe(this.item, this.action);
  final WorldItem item;
  final SwipeAction action;
}

@immutable
class DeckState {
  const DeckState({
    this.queue = const [],
    this.loading = true,
    this.exhausted = false,
    this.failure,
    this.unavailableReason,
    this.swiped = 0,
    this.last,
  });

  /// Front first: index 0 is the card on top.
  final List<DeckEntry> queue;

  /// A feed request is in flight.
  final bool loading;

  /// The feed said there is nothing past the cards already fetched (practically never).
  final bool exhausted;

  /// The last page failed. The queue is untouched: cards on screen stay on screen.
  final AppError? failure;
  final String? unavailableReason;

  /// Swipes this profile has made in all, as far as this screen knows.
  final int swiped;
  final LastSwipe? last;

  DeckEntry? get top => queue.isEmpty ? null : queue.first;

  int get cardsLeft => queue.whereType<CardEntry>().length;

  bool get canUndo => last != null;

  /// Nothing to show and nothing coming: the end of the feed, or a feed with nothing new in it.
  bool get isEmpty => queue.isEmpty && !loading && failure == null;

  DeckState copyWith({
    List<DeckEntry>? queue,
    bool? loading,
    bool? exhausted,
    AppError? failure,
    bool clearFailure = false,
    String? unavailableReason,
    bool clearUnavailable = false,
    int? swiped,
    LastSwipe? last,
    bool clearLast = false,
  }) =>
      DeckState(
        queue: queue ?? this.queue,
        loading: loading ?? this.loading,
        exhausted: exhausted ?? this.exhausted,
        failure: clearFailure ? null : failure ?? this.failure,
        unavailableReason: clearUnavailable ? null : unavailableReason ?? this.unavailableReason,
        swiped: swiped ?? this.swiped,
        last: clearLast ? null : last ?? this.last,
      );
}

/// The endless deck: the queue of cards, the pages that keep it full, and the verdicts on them.
///
/// Swipes are optimistic. The card leaves the queue at once and the verdict goes to the
/// [SwipeOutbox], which owns delivery, so a failed request never holds the deck or loses the verdict.
class DeckController extends AutoDisposeNotifier<DeckState> {
  String? _cursor;

  /// Every title that has been in the queue, swiped or not: a later page repeating one is dropped.
  final Set<int> _seen = {};

  /// Follow-ups already shown or answered on this visit.
  final Set<String> _questionsSeen = {};
  bool _inFlight = false, _alive = true;

  @override
  DeckState build() {
    _alive = true;
    ref.onDispose(() => _alive = false);
    // Back online: a page that failed for want of a connection is tried again without a tap.
    ref.listen<AsyncValue<bool>>(deviceOnlineProvider, (previous, next) {
      if ((next.valueOrNull ?? false) && !(previous?.valueOrNull ?? true) && state.failure != null) unawaited(retry());
    });
    Future.microtask(_loadMore);
    return const DeckState();
  }

  /// Asks for the next page again after a failure, or after a feed that had nothing new.
  Future<void> retry() {
    state = state.copyWith(clearFailure: true, exhausted: false);
    return _loadMore();
  }

  Future<void> _loadMore() async {
    // One request at a time: a second would repeat the first's cursor and deal the same page twice.
    if (_inFlight || !_alive || state.exhausted) return;
    _inFlight = true;
    state = state.copyWith(loading: true, clearFailure: true);
    try {
      var empty = 0;
      while (_alive) {
        final result = await ref.read(discoverForMeRepositoryProvider).feed(cursor: _cursor);
        if (!_alive) return;
        if (result.isErr) {
          state = state.copyWith(loading: false, failure: result.error);
          return;
        }
        final page = result.value;
        final added = _append(page);
        final done = page.nextCursor == null;
        _cursor = page.nextCursor;
        state = state.copyWith(exhausted: done, unavailableReason: page.unavailableReason, clearUnavailable: page.unavailableReason == null);
        if (done || state.cardsLeft > kPrefetchAt) break;
        // A page of titles all seen before adds nothing; ask again, but not for ever.
        empty = added == 0 ? empty + 1 : 0;
        if (empty >= _kMaxEmptyPages) break;
      }
      state = state.copyWith(loading: false);
    } finally {
      _inFlight = false;
      if (_alive && state.loading) state = state.copyWith(loading: false);
    }
  }

  /// Adds a page's new cards, then its follow-up question after them. Returns how many cards were new.
  int _append(FeedPage page) {
    final fresh = <DeckEntry>[];
    for (final item in page.items) {
      // Without an AniList id a verdict cannot be recorded, so the card is not offered.
      if (item.anilistId <= 0 || !_seen.add(item.anilistId)) continue;
      fresh.add(CardEntry(item));
    }
    final q = page.question;
    final cards = fresh.length;
    if (q != null && _questionsSeen.add(q.id)) fresh.add(QuestionEntry(q));
    state = state.copyWith(queue: [...state.queue, ...fresh], swiped: page.swiped > state.swiped ? page.swiped : null);
    return cards;
  }

  void _prefetch() {
    if (!_inFlight && !state.exhausted && state.failure == null && state.cardsLeft <= kPrefetchAt) unawaited(_loadMore());
  }

  /// Gives the top card its verdict. Returns the card, or null when the top is not a card.
  WorldItem? swipe(SwipeAction action) {
    final top = state.top;
    if (top is! CardEntry) return null;
    ref.read(swipeOutboxProvider.notifier).enqueueSwipe(SwipeRecord.of(top.item, action));
    state = state.copyWith(queue: state.queue.sublist(1), swiped: state.swiped + 1, last: LastSwipe(top.item, action));
    _prefetch();
    return top.item;
  }

  /// Takes back the last swipe: the card returns to the top and the server is told. One level only.
  WorldItem? undo() {
    final last = state.last;
    if (last == null) return null;
    ref.read(swipeOutboxProvider.notifier).enqueueUndo(last.item.anilistId);
    state = state.copyWith(queue: [CardEntry(last.item), ...state.queue], swiped: state.swiped > 0 ? state.swiped - 1 : 0, clearLast: true);
    return last.item;
  }

  /// A follow-up card was answered: it leaves the deck and the answer goes to the interview.
  void answerQuestion(Question question, Object? value) {
    _dropQuestion(question);
    unawaited(ref.read(interviewControllerProvider.notifier).answer(question, value));
  }

  void skipQuestion(Question question) {
    _dropQuestion(question);
    unawaited(ref.read(interviewControllerProvider.notifier).skip(question));
  }

  void _dropQuestion(Question question) {
    state = state.copyWith(queue: [for (final e in state.queue) if (!(e is QuestionEntry && e.question.id == question.id)) e]);
    _prefetch();
  }
}

final deckControllerProvider = NotifierProvider.autoDispose<DeckController, DeckState>(
  DeckController.new,
  name: 'deckController',
);
