import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/core/error/app_error.dart';
import 'package:manhwamaniacs/core/utils/result.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/interview_state.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/interview_controller.dart';

import 'discover_fakes.dart';

final _pacing = singleQuestion('pacing');
final _genres = multiQuestion('genres');
final _violence = scaleQuestion('violence');
final _favourites = textQuestion('favourites');

InterviewState _fresh() => interviewOf([_pacing, _genres, _violence, _favourites]);

Future<({ProviderContainer c, FakeDiscoverRepo repo, InterviewController ctl})> open(FakeDiscoverRepo repo) async {
  final env = discoverContainer(repo: repo);
  addTearDown(env.container.dispose);
  addTearDown(env.online.close);
  env.container.listen(interviewControllerProvider, (_, __) {});
  await pumpEventQueue();
  return (c: env.container, repo: repo, ctl: env.container.read(interviewControllerProvider.notifier));
}

InterviewView view(ProviderContainer c) => c.read(interviewControllerProvider);

void main() {
  test('loads on open; a reader who has never answered is offered the interview first', () async {
    final t = await open(FakeDiscoverRepo(interviewState: _fresh()));
    expect(view(t.c).loading, isFalse);
    expect(view(t.c).data!.questions, hasLength(4));
    expect(view(t.c).showIntro, isTrue);
    expect(view(t.c).open, isFalse);
    t.ctl.dismissIntro();
    expect(view(t.c).showIntro, isFalse);
  });

  test('the offer is not made to a reader who has answered or skipped something', () async {
    final answered = await open(FakeDiscoverRepo(interviewState: interviewOf([_pacing, _genres], answers: {'pacing': 'a'})));
    expect(view(answered.c).showIntro, isFalse);
    final skipped = await open(FakeDiscoverRepo(interviewState: interviewOf([_pacing, _genres], skipped: {'pacing'})));
    expect(view(skipped.c).showIntro, isFalse);
  });

  test('a failed load leaves no offer and no interview: the deck is simply the screen', () async {
    final repo = FakeDiscoverRepo()..interviewError = networkDown;
    final t = await open(repo);
    expect(view(t.c).data, isNull);
    expect(view(t.c).loadError, isNotNull);
    expect(view(t.c).showIntro, isFalse);
    repo
      ..interviewError = null
      ..interviewState = _fresh();
    await t.ctl.load();
    expect(view(t.c).data, isNotNull);
    expect(view(t.c).loadError, isNull);
  });

  test('opening resumes at the server\'s next question', () async {
    final t = await open(FakeDiscoverRepo(interviewState: interviewOf([_pacing, _genres, _violence], answers: {'pacing': 'a'}, nextId: 'violence')));
    t.ctl.open();
    expect(view(t.c).open, isTrue);
    expect(view(t.c).currentId, 'violence');
    expect(view(t.c).progressLabel, '1 of 3');
  });

  test('opening at a given question lets the reader change an earlier answer', () async {
    final t = await open(FakeDiscoverRepo(interviewState: interviewOf([_pacing, _genres], answers: {'pacing': 'a'})));
    t.ctl.open(questionId: 'pacing');
    expect(view(t.c).currentId, 'pacing');
  });

  test('answering moves to the next open question and saves the whole interview', () async {
    final repo = FakeDiscoverRepo(interviewState: _fresh());
    final t = await open(repo);
    t.ctl.open();
    expect(view(t.c).currentId, 'pacing');
    await t.ctl.answer(_pacing, 'b');
    expect(view(t.c).currentId, 'genres');
    expect(view(t.c).data!.answers, {'pacing': 'b'});
    await pumpEventQueue();
    expect(repo.saves.single.answers, {'pacing': 'b'});
    expect(repo.saves.single.skipped, isEmpty);
    expect(view(t.c).saveFailed, isFalse);
    await t.ctl.answer(_genres, ['x', 'y']);
    await pumpEventQueue();
    expect(repo.saves.last.answers, {'pacing': 'b', 'genres': ['x', 'y']});
  });

  test('skipping records the skip, moves on, and clears an earlier answer to that question', () async {
    final repo = FakeDiscoverRepo(interviewState: interviewOf([_pacing, _genres], answers: {'pacing': 'a'}));
    final t = await open(repo);
    t.ctl.open(questionId: 'pacing');
    await t.ctl.skip(_pacing);
    await pumpEventQueue();
    expect(view(t.c).data!.skipped, {'pacing'});
    expect(view(t.c).data!.answers, isEmpty);
    expect(view(t.c).currentId, 'genres');
    expect(repo.saves.last.skipped, {'pacing'});
    // The cleared answer is sent as an explicit null, so a server that merges does not keep it.
    expect(repo.saves.last.answers, {'pacing': null});
  });

  test('answering a skipped question un-skips it', () async {
    final repo = FakeDiscoverRepo(interviewState: interviewOf([_pacing, _genres], skipped: {'pacing'}));
    final t = await open(repo);
    await t.ctl.answer(_pacing, 'c');
    await pumpEventQueue();
    expect(view(t.c).data!.skipped, isEmpty);
    expect(repo.saves.last.skipped, isEmpty);
  });

  test('clearing an answer sends null', () async {
    final repo = FakeDiscoverRepo(interviewState: interviewOf([_pacing], answers: {'pacing': 'a'}));
    final t = await open(repo);
    await t.ctl.answer(_pacing, null);
    await pumpEventQueue();
    expect(repo.saves.last.answers, {'pacing': null});
  });

  test('after the last open question the flow is done, and Back goes to the last one', () async {
    final repo = FakeDiscoverRepo(interviewState: interviewOf([_pacing, _genres], answers: {'pacing': 'a'}));
    final t = await open(repo);
    t.ctl.open();
    expect(view(t.c).currentId, 'genres');
    await t.ctl.skip(_genres);
    expect(view(t.c).open, isTrue);
    expect(view(t.c).currentId, isNull);
    expect(view(t.c).data!.isDone, isTrue);
    expect(t.ctl.canGoBack, isTrue);
    t.ctl.back();
    expect(view(t.c).currentId, 'genres');
    t.ctl.back();
    expect(view(t.c).currentId, 'pacing');
    expect(t.ctl.canGoBack, isFalse);
    t.ctl.back();
    expect(view(t.c).currentId, 'pacing');
  });

  test('leaving for the deck keeps the answers; the next open resumes where it stopped', () async {
    final repo = FakeDiscoverRepo(interviewState: _fresh());
    final t = await open(repo);
    t.ctl.open();
    await t.ctl.answer(_pacing, 'a');
    t.ctl.close();
    expect(view(t.c).open, isFalse);
    expect(view(t.c).showIntro, isFalse);
    t.ctl.open();
    expect(view(t.c).currentId, 'genres');
  });

  test('a failed save keeps the answer on screen, says so, and the next save repairs it', () async {
    final repo = FakeDiscoverRepo(interviewState: _fresh());
    repo.onSave = (a, s, n) async => n == 1 ? const Err(networkDown) : Ok(interviewOf([_pacing, _genres, _violence, _favourites], answers: {'pacing': 'a'}));
    final t = await open(repo);
    await t.ctl.answer(_pacing, 'a');
    await pumpEventQueue();
    expect(view(t.c).saveFailed, isTrue);
    expect(view(t.c).data!.answers, {'pacing': 'a'});
    await t.ctl.answer(_genres, ['x']);
    await pumpEventQueue();
    expect(view(t.c).saveFailed, isFalse);
    expect(repo.saves.last.answers, {'pacing': 'a', 'genres': ['x']});
  });

  test('Retry sends again', () async {
    final repo = FakeDiscoverRepo(interviewState: _fresh());
    repo.onSave = (a, s, n) async => n == 1 ? const Err(networkDown) : Ok(_fresh());
    final t = await open(repo);
    await t.ctl.answer(_pacing, 'a');
    await pumpEventQueue();
    expect(view(t.c).saveFailed, isTrue);
    await t.ctl.retrySave();
    expect(view(t.c).saveFailed, isFalse);
    expect(repo.saves, hasLength(2));
  });

  test('saves go one at a time: a second answer waits for the first, and goes out with both', () async {
    final repo = FakeDiscoverRepo(interviewState: _fresh());
    final first = Completer<Result<InterviewState>>();
    repo.onSave = (a, s, n) => n == 1 ? first.future : Future.value(Ok(_fresh()));
    final t = await open(repo);
    unawaited(t.ctl.answer(_pacing, 'a'));
    await pumpEventQueue();
    expect(view(t.c).saving, isTrue);
    unawaited(t.ctl.answer(_genres, ['x']));
    await pumpEventQueue();
    expect(repo.saves, hasLength(1));
    first.complete(Ok(_fresh()));
    await pumpEventQueue();
    expect(repo.saves, hasLength(2));
    expect(repo.saves.last.answers, {'pacing': 'a', 'genres': ['x']});
    expect(view(t.c).saving, isFalse);
  });

  test('the server\'s counts replace the local ones after a save', () async {
    final repo = FakeDiscoverRepo(interviewState: _fresh());
    repo.onSave = (a, s, n) async => const Ok(InterviewState(answered: 9, total: 25, nextId: 'genres'));
    final t = await open(repo);
    await t.ctl.answer(_pacing, 'a');
    await pumpEventQueue();
    expect(view(t.c).progressLabel, '9 of 25');
    // The answers on screen are the reader's own, not the (empty) ones that answer carried.
    expect(view(t.c).data!.answers, {'pacing': 'a'});
  });

  test('values the server refuses (422) put the screen back to what the server holds, and stop', () async {
    final repo = FakeDiscoverRepo(interviewState: _fresh());
    repo.onSave = (a, s, n) async => const Err(ApiError(statusCode: 422, code: 'taste_invalid', message: 'bad'));
    final t = await open(repo);
    await t.ctl.answer(_pacing, 'a');
    await pumpEventQueue();
    expect(repo.saves, hasLength(1));
    expect(view(t.c).data!.answers, isEmpty);
    expect(view(t.c).saveFailed, isTrue);
    expect(repo.interviewLoads, 2);
  });

  test('a follow-up from the deck that the interview does not list is recorded and kept', () async {
    final repo = FakeDiscoverRepo(interviewState: interviewOf([_pacing], answers: {'pacing': 'a'}));
    final t = await open(repo);
    await t.ctl.answer(singleQuestion('extra'), 'b');
    await pumpEventQueue();
    expect(repo.saves.last.answers, {'pacing': 'a', 'extra': 'b'});
    expect(view(t.c).open, isFalse);
  });

  test('a deck answer before the interview has loaded waits for it, then saves', () async {
    final repo = FakeDiscoverRepo(interviewState: interviewOf([_pacing], answers: {'pacing': 'a'}));
    final env = discoverContainer(repo: repo);
    addTearDown(env.container.dispose);
    addTearDown(env.online.close);
    env.container.listen(interviewControllerProvider, (_, __) {});
    await env.container.read(interviewControllerProvider.notifier).answer(singleQuestion('extra'), 'b');
    await pumpEventQueue();
    expect(repo.saves.last.answers, {'pacing': 'a', 'extra': 'b'});
  });
}
