import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/core/error/app_error.dart';
import 'package:manhwamaniacs/core/utils/pagination.dart';
import 'package:manhwamaniacs/core/utils/result.dart';
import 'package:manhwamaniacs/features/auth/models/auth_state.dart';
import 'package:manhwamaniacs/features/auth/models/auth_user.dart';
import 'package:manhwamaniacs/features/auth/providers/auth_controller.dart';
import 'package:manhwamaniacs/features/content_mode/content_mode.dart';
import 'package:manhwamaniacs/features/content_mode/content_mode_controller.dart';
import 'package:manhwamaniacs/features/library/models/continue_reading_item.dart';
import 'package:manhwamaniacs/features/library/models/followed_series.dart';
import 'package:manhwamaniacs/features/library/providers/dashboard_providers.dart';
import 'package:manhwamaniacs/features/library/repositories/library_repository.dart';
import 'package:manhwamaniacs/features/novels/providers/novels_gate_provider.dart';
import 'package:manhwamaniacs/features/profiles/models/mood.dart';
import 'package:manhwamaniacs/features/profiles/models/profile.dart';
import 'package:manhwamaniacs/features/profiles/providers/profiles_providers.dart';
import 'package:manhwamaniacs/features/reading_widget/reading_widget.dart';
import 'package:manhwamaniacs/features/settings/providers/settings_provider.dart';
import 'package:manhwamaniacs/features/settings/repositories/mature_settings_repository.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';
import 'package:manhwamaniacs/shared/providers/repository_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/test_overrides.dart';

ContinueReadingItem _row(String key, {String source = 'src', String? chapter, double number = 1, int page = 1, int pages = 10, String? title, String? cover}) =>
    ContinueReadingItem(sourceId: source, seriesKey: key, chapterKey: chapter ?? 'c1', chapterNumber: number, lastPage: page, pageCount: pages, title: title ?? key, coverUrl: cover);

FollowedSeries _follow(String key, String rating, {String source = 'src'}) => FollowedSeries(
      id: key.hashCode, sourceId: source, seriesKey: key, title: key, coverUrl: '', isFavorite: false, readingStatus: 'reading',
      notify: true, sortOrder: 0, contentRating: '', rating: rating, chapterCount: 1,);

Profile _profile(int id) => Profile(id: id, name: 'P$id', avatarKey: null, mood: Mood.neutral, sortOrder: 0, matureContentEnabled: false, createdAt: DateTime.utc(2024));

class _Auth extends AuthController {
  @override
  AuthState build() => AuthAuthenticated(AuthUser(id: 1, username: 't', isAdmin: true, createdAt: DateTime.utc(2024)));
  void to(AuthState s) => state = s;
}

class _Mature implements MatureSettingsRepository {
  bool on = false;
  @override
  Future<Result<bool>> getMatureEnabled() async => Ok(on);
  @override
  Future<Result<bool>> setMatureEnabled(bool enabled) async => Ok(on = enabled);
}

/// The server: rows per profile (by the header the request would carry), 18+ rows only while the gate is open.
class _Library extends Fake implements LibraryRepository {
  _Library(this.header, this.gate);
  final String? Function() header;
  final _Mature gate;
  Map<String?, List<ContinueReadingItem>> rows = {};
  Map<String, String> ratings = {};
  bool down = false;
  int calls = 0;

  @override
  Future<Result<List<ContinueReadingItem>>> continueReading({int limit = 10}) async {
    calls++;
    if (down) return const Err(NetworkError(message: 'down'));
    return Ok([for (final r in rows[header()] ?? const <ContinueReadingItem>[]) if (gate.on || ratings[r.seriesKey] != 'mature') r]);
  }

  @override
  Future<Result<PagedResult<FollowedSeries>>> listSeries({
    int page = 1, int perPage = 40, String? sort, String? search, String? readingStatus, bool? isFavorite, List<int>? tagIds, bool? newOnly, int? collectionId,
  }) async {
    if (down) return const Err(NetworkError(message: 'down'));
    final all = [for (final r in rows[header()] ?? const <ContinueReadingItem>[]) if (ratings[r.seriesKey] != null) _follow(r.seriesKey, ratings[r.seriesKey]!, source: r.sourceId)];
    return Ok(PagedResult(items: all, total: all.length, page: 1, perPage: perPage, hasNext: false));
  }
}

class _Rig {
  late ProviderContainer c;
  late _Library lib;
  final gate = _Mature();
  final sent = <List<Map<Object?, Object?>>>[];

  List<String> get lastTitles => [for (final s in sent.last) s['title']! as String];

  Future<void> settle() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }
}

Future<_Rig> _rig({bool available = true, bool mature = false, Map<String, Object> prefs = const {}}) async {
  final r = _Rig()..gate.on = mature;
  SharedPreferences.setMockInitialValues({
    'mm.active_profile': jsonEncode(_profile(1).toSnapshot().toJson()),
    ...prefs,
  });
  final p = await SharedPreferences.getInstance();
  const channel = MethodChannel('mm/reading_widget');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    if (call.method == 'available') return available;
    r.sent.add(((call.arguments as Map)['series'] as List).cast<Map<Object?, Object?>>());
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  r.lib = _Library(() => r.c.read(dioProvider).options.headers['X-Profile-Id'] as String?, r.gate);
  r.c = ProviderContainer(overrides: [
    sharedPrefsProvider.overrideWithValue(p),
    apiBaseUrlOverride('https://x.test'),
    authControllerProvider.overrideWith(_Auth.new),
    matureSettingsRepositoryProvider.overrideWithValue(r.gate),
    libraryRepositoryProvider.overrideWithValue(r.lib),
    novelsGateProvider.overrideWith((ref) async => true),
    sourceModeIndexProvider.overrideWith((ref) => const {'src': ContentMode.manga, 'nv': ContentMode.novel}),
    readingWidgetCoverProvider.overrideWithValue((url) async => '/covers/$url'),
  ],);
  addTearDown(r.c.dispose);
  return r;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  Future<void> start(_Rig r) async {
    r.c.listen(readingWidgetSyncProvider, (_, __) {});
    await r.settle();
  }

  test('what is sent matches the file the widget decodes, manga and novel', () async {
    final r = await _rig();
    r.lib
      ..rows['1'] = [
        _row('tower/of-dawn', chapter: 'tower/12', number: 12, page: 7, pages: 20, title: 'Tower of Dawn', cover: 'tower.webp'),
        _row('shadow', source: 'nv', chapter: '5', number: 5.5, page: 60, pages: 100, title: 'Shadow Slave'),
      ]
      ..ratings = {'tower/of-dawn': 'safe', 'shadow': 'unknown'};
    await start(r);
    // The bridge swaps the cover's path for the name of the small copy; everything else goes through as it is.
    final asStored = [
      for (final s in r.sent.last) {...s, if (s['cover'] case final String p) 'cover': p.split('/').last.replaceFirst('.webp', '.jpg')},
    ];
    final file = jsonDecode(File('test/fixtures/reading_widget/series.json').readAsStringSync()) as Map<String, dynamic>;
    expect(asStored, file['series']);
    expect(r.sent.last.first['cover'], '/covers/tower.webp');
  });

  test('the fixture has exactly the fields the Swift side decodes', () {
    final swift = File('ios/ManiacsWidgets/ContinueReadingWidget.swift').readAsStringSync();
    final body = RegExp(r'struct Series: Decodable \{(.*?)\n  \}', dotAll: true).firstMatch(swift)![1]!;
    final fields = {for (final m in RegExp(r'var (\w+): (\w+\??)').allMatches(body)) m[1]!: m[2]!};
    expect(fields, {'title': 'String', 'chapter': 'String', 'progress': 'Double', 'link': 'String', 'cover': 'String?'});
    final rows = (jsonDecode(File('test/fixtures/reading_widget/series.json').readAsStringSync()) as Map)['series'] as List;
    for (final row in rows.cast<Map<String, dynamic>>()) {
      expect(fields.keys.toSet().containsAll(row.keys), isTrue);
      for (final f in fields.entries.where((f) => !f.value.endsWith('?'))) {
        expect(row[f.key], isNotNull, reason: f.key);
      }
    }
  });

  test('three at most, and nothing is sent again until the list changes', () async {
    final r = await _rig();
    r.lib
      ..rows['1'] = [for (final k in ['a', 'b', 'c', 'd']) _row(k)]
      ..ratings = {for (final k in ['a', 'b', 'c', 'd']) k: 'safe'};
    await start(r);
    expect(r.lastTitles, ['a', 'b', 'c']);
    final before = r.sent.length;
    r.c.invalidate(continueReadingProvider);
    await r.settle();
    expect(r.sent.length, before, reason: 'the same list');
    r.lib.rows['1'] = [_row('b', page: 5), _row('a')];
    r.c.invalidate(continueReadingProvider);
    await r.settle();
    expect(r.sent.length, before + 1);
    expect(r.lastTitles, ['b', 'a']);
    expect(r.sent.last.first['progress'], 0.5);
  });

  test('a failed fetch leaves the last list in the widget', () async {
    final r = await _rig();
    r.lib
      ..rows['1'] = [_row('a')]
      ..ratings = {'a': 'safe'};
    await start(r);
    final before = r.sent.length;
    r.lib.down = true;
    r.c.invalidate(continueReadingProvider);
    await r.settle();
    expect(r.sent.length, before);
  });

  test('signing out empties the widget', () async {
    final r = await _rig();
    r.lib
      ..rows['1'] = [_row('a')]
      ..ratings = {'a': 'safe'};
    await start(r);
    expect(r.lastTitles, ['a']);
    (r.c.read(authControllerProvider.notifier) as _Auth).to(const AuthUnauthenticated());
    await r.settle();
    expect(r.sent.last, isEmpty);
  });

  test('a session still being restored leaves the widget alone; another profile at launch empties it first', () async {
    final r = await _rig(prefs: {'mm.widget.scope': 'u1p9'});
    r.lib
      ..rows['1'] = [_row('a')]
      ..ratings = {'a': 'safe'};
    (r.c.read(authControllerProvider.notifier) as _Auth).to(const AuthUnknown());
    await start(r);
    expect(r.sent, isEmpty);
    (r.c.read(authControllerProvider.notifier) as _Auth).to(AuthAuthenticated(AuthUser(id: 1, username: 't', isAdmin: true, createdAt: DateTime.utc(2024))));
    await r.settle();
    expect(r.sent.first, isEmpty);
    expect(r.lastTitles, ['a']);
  });

  test('a profile switch empties the widget, then shows the new profile and never the old one again', () async {
    final r = await _rig();
    r.lib
      ..rows = {'1': [_row('mine')], '2': [_row('theirs')]}
      ..ratings = {'mine': 'safe', 'theirs': 'safe'};
    await start(r);
    expect(r.lastTitles, ['mine']);
    final before = r.sent.length;
    await r.c.read(activeProfileProvider.notifier).select(_profile(2));
    await r.settle();
    final after = r.sent.sublist(before);
    expect(after.first, isEmpty);
    expect([for (final s in after) for (final e in s) e['title']], ['theirs']);
  });

  test('18+ series stay out by default, also one whose rating is not known', () async {
    final r = await _rig(mature: true);
    r.lib
      ..rows['1'] = [_row('adult'), _row('stranger'), _row('a')]
      ..ratings = {'adult': 'mature', 'a': 'safe'};
    await start(r);
    expect(r.lastTitles, ['a']);
  });

  test('the switch lets them in, and closing the 18+ gate takes them out again', () async {
    final r = await _rig(mature: true);
    r.lib
      ..rows['1'] = [_row('adult'), _row('a')]
      ..ratings = {'adult': 'mature', 'a': 'safe'};
    await start(r);
    await r.c.read(readingWidgetMatureProvider.notifier).set(true);
    await r.settle();
    expect(r.lastTitles, ['adult', 'a']);
    final before = r.sent.length;
    await r.c.read(matureContentProvider.notifier).setEnabled(false);
    await r.settle();
    expect([for (final s in r.sent.sublist(before)) for (final e in s) e['title']], isNot(contains('adult')));
    expect(r.lastTitles, ['a']);
    expect(r.c.read(readingWidgetMatureProvider), isTrue, reason: 'the switch keeps its place for when the gate opens again');
  });

  test('without a shared container, or off iOS, nothing is asked for or sent', () async {
    final none = await _rig(available: false);
    await start(none);
    expect(none.sent, isEmpty);
    expect(none.lib.calls, 0);

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final android = await _rig();
    await start(android);
    expect(android.sent, isEmpty);
    expect(android.lib.calls, 0);
  });
}
