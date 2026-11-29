import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/core/error/app_error.dart';
import 'package:manhwamaniacs/core/network/interceptors/error_interceptor.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/swipe_action.dart';
import 'package:manhwamaniacs/features/discover_for_me/repositories/discover_for_me_repository_impl.dart';

class _Adapter implements HttpClientAdapter {
  _Adapter(this.reply);
  final (int, Object?) Function(RequestOptions o) reply;
  final calls = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? b, Future<void>? cancel) async {
    calls.add(o);
    final (status, body) = reply(o);
    return ResponseBody.fromString(body == null ? '' : jsonEncode(body), status, headers: {'content-type': ['application/json']});
  }

  @override
  void close({bool force = false}) {}
}

({DiscoverForMeRepositoryImpl repo, _Adapter adapter}) _rig((int, Object?) Function(RequestOptions o) reply) {
  final adapter = _Adapter(reply);
  final dio = Dio(BaseOptions(baseUrl: 'http://x'))
    ..httpClientAdapter = adapter
    ..interceptors.add(ErrorInterceptor());
  return (repo: DiscoverForMeRepositoryImpl(dio), adapter: adapter);
}

void main() {
  test('GET /discover/interview reads the state', () async {
    final r = _rig((o) => (
          200,
          {
            'questions': [
              {'id': 'pacing', 'prompt': 'How fast?', 'kind': 'single', 'options': [{'id': 'slow', 'label': 'Slow'}]},
            ],
            'answers': {'pacing': 'slow'},
            'skipped': <String>[],
            'answered': 1,
            'total': 25,
            'next_id': null,
          },
        ),);
    final result = await r.repo.interview();
    expect(r.adapter.calls.single.method, 'GET');
    expect(r.adapter.calls.single.path, '/discover/interview');
    expect(result.value.answers, {'pacing': 'slow'});
    expect(result.value.total, 25);
  });

  test('PUT /discover/interview sends the answers, nulls included, and the skipped ids', () async {
    final r = _rig((o) => (200, {'questions': <dynamic>[], 'answers': <String, dynamic>{}, 'skipped': ['b']}));
    final result = await r.repo.saveInterview(answers: {'a': 'x', 'c': null, 'm': ['p', 'q'], 's': 4}, skipped: {'b'});
    final call = r.adapter.calls.single;
    expect(call.method, 'PUT');
    expect(call.path, '/discover/interview');
    expect(call.data, {'answers': {'a': 'x', 'c': null, 'm': ['p', 'q'], 's': 4}, 'skipped': ['b']});
    expect(result.value.skipped, {'b'});
  });

  test('a rejected answer (422 taste_invalid) arrives as the API error', () async {
    final r = _rig((o) => (422, {'code': 'taste_invalid', 'message': 'Unknown option.'}));
    final result = await r.repo.saveInterview(answers: {'a': 'zzz'}, skipped: {});
    expect(result.isErr, isTrue);
    final e = result.error as ApiError;
    expect((e.statusCode, e.code), (422, 'taste_invalid'));
  });

  test('GET /discover/feed sends the cursor and a limit held to 1..20', () async {
    final r = _rig((o) => (200, {'items': [{'anilist_id': 1, 'title': 'One'}], 'next_cursor': 'n2', 'swiped': 3}));
    final first = await r.repo.feed();
    expect(r.adapter.calls.last.path, '/discover/feed');
    expect(r.adapter.calls.last.queryParameters, {'limit': 10});
    await r.repo.feed(cursor: 'abc', limit: 50);
    expect(r.adapter.calls.last.queryParameters, {'limit': 20, 'cursor': 'abc'});
    await r.repo.feed(limit: 0);
    expect(r.adapter.calls.last.queryParameters, {'limit': 1});
    expect(first.value.items.single.title, 'One');
    expect(first.value.nextCursor, 'n2');
  });

  test('POST /discover/swipe sends the id, the verdict, genres and tags; DELETE undoes by id', () async {
    final r = _rig((o) => (200, {'ok': true, 'swiped': o.method == 'POST' ? 42 : 41}));
    final sent = await r.repo.swipe(const SwipeRecord(anilistId: 105398, action: SwipeAction.alreadyRead, genres: ['Action'], tags: ['Regression']));
    expect(r.adapter.calls.last.method, 'POST');
    expect(r.adapter.calls.last.path, '/discover/swipe');
    expect(r.adapter.calls.last.data, {'anilist_id': 105398, 'action': 'already_read', 'genres': ['Action'], 'tags': ['Regression']});
    expect(sent.value.swiped, 42);
    final undone = await r.repo.undoSwipe(105398);
    expect(r.adapter.calls.last.method, 'DELETE');
    expect(r.adapter.calls.last.path, '/discover/swipe/105398');
    expect(undone.value.swiped, 41);
  });

  test('an empty or odd 2xx body is still a saved swipe; a server error is an error', () async {
    final empty = _rig((o) => (200, null));
    expect((await empty.repo.swipe(const SwipeRecord(anilistId: 1, action: SwipeAction.notInterested))).value.ok, isTrue);
    final odd = _rig((o) => (200, ['not', 'an', 'object']));
    expect((await odd.repo.undoSwipe(1)).isOk, isTrue);
    final down = _rig((o) => (503, {'code': 'unavailable', 'message': 'down'}));
    final result = await down.repo.feed();
    expect(result.isErr, isTrue);
    expect((result.error as ApiError).isServerError, isTrue);
  });
}
