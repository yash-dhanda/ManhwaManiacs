import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/core/error/app_error.dart';
import 'package:manhwamaniacs/core/utils/result.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/feed_page.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/interview_state.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/question.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/swipe_action.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/discover_for_me_providers.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/swipe_outbox.dart';
import 'package:manhwamaniacs/features/discover_for_me/repositories/discover_for_me_repository.dart';
import 'package:manhwamaniacs/features/library/models/world_item.dart';
import 'package:manhwamaniacs/features/library/providers/device_online_provider.dart';
import 'package:manhwamaniacs/features/updates/providers/updates_provider.dart';

const asuraSource = WorldAvailability(sourceId: 'asura', sourceName: 'AsuraScans', seriesKey: 'k1');

/// A card the feed deals. Title "Title {id}"; on [on] sources only.
WorldItem card(int id, {List<WorldAvailability> on = const [], String? why}) => WorldItem(
      title: 'Title $id',
      anilistId: id,
      format: 'Manhwa',
      country: 'KR',
      status: 'Ongoing',
      chapters: 100 + id,
      rating: 8.1,
      genres: const ['Action', 'Fantasy'],
      tags: const ['Regression'],
      available: on,
      why: why,
    );

FeedPage pageOf(Iterable<int> ids, {String? next = 'c', Question? question, String? reason, int swiped = 0}) =>
    FeedPage(items: [for (final id in ids) card(id)], nextCursor: next, question: question, swiped: swiped, unavailableReason: reason);

Question singleQuestion(String id, {List<String> options = const ['a', 'b', 'c']}) => Question(
      id: id,
      prompt: 'Question $id?',
      kind: QuestionKind.single,
      group: 'Story',
      options: [for (final o in options) QuestionOption(id: o, label: 'Option $o', hint: o == 'a' ? 'The first' : null)],
    );

Question multiQuestion(String id, {int cap = 2}) => Question(
      id: id,
      prompt: 'Pick up to $cap',
      kind: QuestionKind.multi,
      options: const [QuestionOption(id: 'x', label: 'X'), QuestionOption(id: 'y', label: 'Y'), QuestionOption(id: 'z', label: 'Z')],
      maxChoices: cap,
    );

Question scaleQuestion(String id) => Question(id: id, prompt: 'How much?', kind: QuestionKind.scale, scale: const QuestionScale(low: 'Rarely', high: 'Lots'));

Question textQuestion(String id) => Question(id: id, prompt: 'Name some favourites', kind: QuestionKind.text, maxText: 5);

InterviewState interviewOf(List<Question> questions, {Map<String, Object> answers = const {}, Set<String> skipped = const {}, String? nextId, int? total}) => InterviewState(
      questions: questions,
      answers: answers,
      skipped: skipped,
      answered: answers.length,
      total: total ?? questions.length,
      nextId: nextId,
    );

const networkDown = NetworkError(message: 'down');

/// A repository whose answers the test scripts. Every call is recorded.
class FakeDiscoverRepo implements DiscoverForMeRepository {
  FakeDiscoverRepo({
    this.interviewState,
    List<Result<FeedPage>>? pages,
  }) : _pages = [...?pages];

  InterviewState? interviewState;
  AppError? interviewError;
  final List<Result<FeedPage>> _pages;

  /// Overrides the queued pages: it sees the cursor and may wait on a completer.
  Future<Result<FeedPage>> Function(String? cursor)? onFeed;
  Future<Result<SwipeAck>> Function(SwipeRecord record, int call)? onSwipe;
  Future<Result<SwipeAck>> Function(int anilistId, int call)? onUndo;
  Future<Result<InterviewState>> Function(Map<String, Object?> answers, Set<String> skipped, int call)? onSave;

  final feedCursors = <String?>[];
  final swipes = <SwipeRecord>[];
  final undos = <int>[];
  final saves = <({Map<String, Object?> answers, Set<String> skipped})>[];
  int interviewLoads = 0;

  void queuePage(Result<FeedPage> r) => _pages.add(r);

  @override
  Future<Result<InterviewState>> interview() async {
    interviewLoads++;
    if (interviewError != null) return Err(interviewError!);
    return Ok(interviewState ?? const InterviewState());
  }

  @override
  Future<Result<InterviewState>> saveInterview({required Map<String, Object?> answers, required Set<String> skipped}) {
    saves.add((answers: {...answers}, skipped: {...skipped}));
    final handler = onSave;
    if (handler != null) return handler(answers, skipped, saves.length);
    return Future.value(Ok(interviewState ?? const InterviewState()));
  }

  @override
  Future<Result<FeedPage>> feed({String? cursor, int limit = 10}) {
    feedCursors.add(cursor);
    final handler = onFeed;
    if (handler != null) return handler(cursor);
    if (_pages.isEmpty) return Future.value(const Ok(FeedPage()));
    return Future.value(_pages.removeAt(0));
  }

  @override
  Future<Result<SwipeAck>> swipe(SwipeRecord record) {
    swipes.add(record);
    final handler = onSwipe;
    return handler != null ? handler(record, swipes.length) : Future.value(const Ok(SwipeAck()));
  }

  @override
  Future<Result<SwipeAck>> undoSwipe(int anilistId) {
    undos.add(anilistId);
    final handler = onUndo;
    return handler != null ? handler(anilistId, undos.length) : Future.value(const Ok(SwipeAck()));
  }
}

/// A container with the fake repository, a controllable network and no waiting between retries.
({ProviderContainer container, FakeDiscoverRepo repo, StreamController<bool> online}) discoverContainer({FakeDiscoverRepo? repo, bool online = true}) {
  final fake = repo ?? FakeDiscoverRepo();
  // ignore: close_sinks
  final net = StreamController<bool>.broadcast(sync: true);
  final container = ProviderContainer(overrides: [
    discoverForMeRepositoryProvider.overrideWithValue(fake),
    deviceOnlineProvider.overrideWith((ref) async* {
      yield online;
      yield* net.stream;
    }),
    swipeRetryDelayProvider.overrideWithValue((_) => Duration.zero),
  ],);
  return (container: container, repo: fake, online: net);
}

/// The follow flow of the series page, recorded instead of sent.
class RecordingUpdates extends UpdatesNotifier {
  RecordingUpdates(this.followed, {this.error});
  final List<String> followed;
  final AppError? error;

  @override
  Future<UpdatesState> build() async => const UpdatesState(notifications: [], unreadCount: 0, followed: []);

  @override
  Future<AppError?> followSeries({required String sourceId, required String seriesKey}) async {
    followed.add('$sourceId/$seriesKey');
    return error;
  }
}

/// A fresh interview: nothing answered, nothing skipped.
InterviewState freshInterview() => interviewOf([singleQuestion('pacing'), multiQuestion('genres'), scaleQuestion('violence'), textQuestion('favourites')]);

/// An interview the reader has already begun, so the deck is what the screen opens on.
InterviewState startedInterview() => interviewOf(
      [singleQuestion('pacing'), multiQuestion('genres'), scaleQuestion('violence'), textQuestion('favourites')],
      answers: {'pacing': 'a'},
      nextId: 'genres',
    );

/// Pages of cards for the screen tests.
abstract final class FeedPageBuilder {
  /// Cards [ids] (those in [on] available on those sources), a [question] after them, and [next] as the cursor.
  static FeedPage cards(List<int> ids, {Map<int, List<WorldAvailability>> on = const {}, Question? question, String? next = 'c', String? why}) => FeedPage(
        items: [for (final id in ids) card(id, on: on[id] ?? const [], why: why)],
        nextCursor: next,
        question: question,
      );
}
