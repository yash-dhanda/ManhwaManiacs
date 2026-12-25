// ignore_for_file: directives_ordering
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:manhwamaniacs/core/storage/secure_storage.dart';
import 'package:manhwamaniacs/core/utils/pagination.dart';
import 'package:manhwamaniacs/core/utils/result.dart';
import 'package:manhwamaniacs/features/auth/models/auth_response.dart';
import 'package:manhwamaniacs/features/auth/models/auth_state.dart';
import 'package:manhwamaniacs/features/auth/models/auth_user.dart';
import 'package:manhwamaniacs/features/auth/providers/auth_controller.dart';
import 'package:manhwamaniacs/features/auth/repositories/auth_repository.dart';
import 'package:manhwamaniacs/features/library/models/followed_series.dart';
import 'package:manhwamaniacs/features/library/repositories/library_repository.dart';
import 'package:manhwamaniacs/features/profiles/models/mood.dart';
import 'package:manhwamaniacs/features/profiles/models/profile.dart';
import 'package:manhwamaniacs/features/profiles/providers/profiles_providers.dart';
import 'package:manhwamaniacs/features/updates/models/update_notification.dart';
import 'package:manhwamaniacs/features/updates/providers/chapter_notices_provider.dart';
import 'package:manhwamaniacs/features/updates/providers/unread_count_provider.dart';
import 'package:manhwamaniacs/features/updates/repositories/updates_repository.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';
import 'package:manhwamaniacs/shared/providers/repository_providers.dart';
import 'package:manhwamaniacs/skins/skins.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/test_overrides.dart';

class _Auth extends AuthController {
  static AuthAuthenticated user(int id) =>
      AuthAuthenticated(AuthUser(id: id, username: 'u$id', isAdmin: false, createdAt: DateTime.utc(2024)));

  @override
  AuthState build() => const AuthUnknown();
  void to(AuthState s) => state = s;
}

class _SignInRepo implements AuthRepository {
  @override
  Future<Result<AuthResponse>> login({required String username, required String password, bool remember = true}) async =>
      Ok(AuthResponse(user: _Auth.user(1).user, token: 'short'));
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Keychain extends SecureStorageService {
  @override
  Future<String?> getAuthToken() async => null;
  @override
  Future<void> setAuthToken(String token) async {}
  @override
  Future<void> clearAuthToken() async {}
}

class _Active extends ActiveProfileNotifier {
  @override
  ActiveProfile? build() => const ActiveProfile(id: 1, name: 'A', avatarKey: null, mood: Mood.neutral);
  void to(int? id) => state = id == null ? null : ActiveProfile(id: id, name: 'P$id', avatarKey: null, mood: Mood.neutral);
}

class _Profiles extends ProfilesNotifier {
  bool notify = true;
  List<Profile> get _rows => [
        for (final id in [1, 2])
          Profile(id: id, name: 'P$id', avatarKey: null, mood: Mood.neutral, sortOrder: 0, matureContentEnabled: false, createdAt: DateTime.utc(2024), notifyEnabled: notify),
      ];
  @override
  Future<List<Profile>> build() async => _rows;
  void setNotify(bool v) {
    notify = v;
    state = AsyncData(_rows);
  }
}

class _Updates implements UpdatesRepository {
  List<int> unread = [7, 40, 12];
  @override
  Future<Result<int>> getUnreadCount() async => Ok(unread.length);
  @override
  Future<Result<List<UpdateNotification>>> listNotifications({bool unreadOnly = false, int limit = 100}) async => Ok([
        for (final id in unread)
          UpdateNotification(id: id, followedSeriesId: 1, sourceId: 's', seriesKey: 'k', chapterKey: '$id', chapterTitle: 't', isRead: false),
      ]);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

FollowedSeries _series(int id, {String rating = 'unknown', bool notify = true}) => FollowedSeries(
      id: id, sourceId: 's', seriesKey: 'k$id', title: 'Title $id', coverUrl: '', isFavorite: false, readingStatus: 'reading', notify: notify, sortOrder: 0,
      contentRating: 'safe', rating: rating, chapterCount: 1,);

class _Library implements LibraryRepository {
  List<FollowedSeries> rows = [_series(1), _series(2, rating: 'mature'), _series(3, rating: 'safe', notify: false)];
  @override
  Future<Result<PagedResult<FollowedSeries>>> listSeries({int page = 1, int perPage = 40, String? sort, String? search, String? readingStatus, bool? isFavorite, List<int>? tagIds, bool? newOnly}) async =>
      Ok(PagedResult(items: rows, total: rows.length, page: 1, perPage: perPage, hasNext: false));
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('mm/chapter_notifier');
  final messenger = binding.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  var granted = true;
  Map<String, String>? tap;
  late _Updates updates;
  late _Library library;

  List<Object?> args(String method) => [for (final c in calls) if (c.method == method) c.arguments];

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    calls.clear();
    granted = true;
    tap = null;
    updates = _Updates();
    library = _Library();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'requestPermission' || 'allowed':
          return granted;
        case 'takeTap':
          final t = tap;
          tap = null;
          return t;
      }
      return null;
    });
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
    channel.setMethodCallHandler(null);
  });

  Future<ProviderContainer> make({bool on = true, GoRouter? router, bool realAuth = false}) async {
    SharedPreferences.setMockInitialValues({if (on) ChapterNoticesNotifier.prefsKey: true});
    final c = ProviderContainer(overrides: [
      sharedPrefsProvider.overrideWithValue(await SharedPreferences.getInstance()),
      apiBaseUrlOverride('https://example.test/'),
      if (realAuth) ...[
        authRepositoryProvider.overrideWithValue(_SignInRepo()),
        secureStorageProvider.overrideWithValue(_Keychain()),
      ] else
        authControllerProvider.overrideWith(_Auth.new),
      activeProfileProvider.overrideWith(_Active.new),
      profilesProvider.overrideWith(_Profiles.new),
      updatesRepositoryProvider.overrideWithValue(updates),
      libraryRepositoryProvider.overrideWithValue(library),
      if (router != null) skinRouterProvider.overrideWithValue(router),
    ],);
    addTearDown(c.dispose);
    return c;
  }

  void signIn(ProviderContainer c, String token) {
    c.read(authTokenStoreProvider).token = token;
    (c.read(authControllerProvider.notifier) as _Auth).to(_Auth.user(1));
  }

  Future<ProviderContainer> running() async {
    final c = await make();
    c.listen(chapterNoticesSyncProvider, (_, __) {});
    signIn(c, 'one');
    await pumpEventQueue();
    return c;
  }

  group('what the phone is given', () {
    test('nothing while the session is being restored, then server, token, profile, mark and titles', () async {
      final c = await make();
      c.listen(chapterNoticesSyncProvider, (_, __) {});
      await pumpEventQueue();
      expect(calls.where((m) => m.method != 'allowed'), isEmpty);
      signIn(c, 'one');
      await pumpEventQueue();
      expect(args('configure'), [
        {'baseUrl': 'https://example.test', 'token': 'one', 'profileId': 1},
      ]);
      expect(args('seen').first, {'id': 40});
      expect(args('series').single, {
        'titles': {'1': 'Title 1', '3': 'Title 3'}, // 2 is 18+
        'muted': [3],
      });
      expect(args('clear'), isEmpty);
    });

    test('a profile switch sends the new id', () async {
      final c = await running();
      (c.read(activeProfileProvider.notifier) as _Active).to(2);
      await pumpEventQueue();
      expect((args('configure').last! as Map)['profileId'], 2);
      expect(args('clear'), isEmpty);
    });

    test('sign-out wipes it, the next sign-in sends the new token', () async {
      final c = await running();
      c.read(authTokenStoreProvider).clear();
      (c.read(authControllerProvider.notifier) as _Auth).to(const AuthUnauthenticated());
      await pumpEventQueue();
      expect(calls.last.method, 'clear');
      signIn(c, 'two');
      await pumpEventQueue();
      expect((args('configure').last! as Map)['token'], 'two');
    });

    test('no profile, the switch off, and the profile notify switch off each wipe it', () async {
      final c = await running();
      (c.read(activeProfileProvider.notifier) as _Active).to(null);
      await pumpEventQueue();
      expect(args('clear'), hasLength(1));
      (c.read(activeProfileProvider.notifier) as _Active).to(1);
      await pumpEventQueue();
      (c.read(profilesProvider.notifier) as _Profiles).setNotify(false);
      await pumpEventQueue();
      expect(args('clear'), hasLength(2));
      (c.read(profilesProvider.notifier) as _Profiles).setNotify(true);
      await pumpEventQueue();
      final sent = args('configure').length;
      await c.read(chapterNoticesProvider.notifier).setOn(false);
      await pumpEventQueue();
      expect(args('clear'), hasLength(3));
      expect(args('configure'), hasLength(sent));
    });

    test('off is the default: no token leaves Dart', () async {
      final c = await make(on: false);
      c.listen(chapterNoticesSyncProvider, (_, __) {});
      signIn(c, 'one');
      await pumpEventQueue();
      expect({for (final m in calls) m.method}, {'clear'});
    });

    test('a session signed in without Keep me signed in is not handed over', () async {
      addTearDown(AuthController.forgetSessionOnlyToken);
      final c = await make(realAuth: true);
      c.listen(chapterNoticesSyncProvider, (_, __) {});
      await pumpEventQueue();
      final auth = c.read(authControllerProvider.notifier);
      await auth.login(username: 'u', password: 'p', remember: false);
      await pumpEventQueue();
      expect(args('configure'), isEmpty);
      auth.onSessionExpired();
      await auth.login(username: 'u', password: 'p', remember: true);
      (c.read(activeProfileProvider.notifier) as _Active).to(1);
      await pumpEventQueue();
      expect(args('configure'), hasLength(1));
    });

    test('off iOS nothing is called', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await running();
      expect(calls, isEmpty);
    });

    test('a series marked 18+ leaves the titles at once', () async {
      final c = await running();
      library.rows = [_series(1, rating: 'mature')];
      // What `matureScopedInvalidators` does (mature_invalidators_test holds it to that).
      c.invalidate(chapterNoticesSyncProvider);
      await pumpEventQueue();
      expect((args('series').last! as Map)['titles'], isEmpty);
    });
  });

  test('leaving the app sends the follows, bells and ratings of the visit', () async {
    await running();
    library.rows = [_series(1, notify: false), _series(4)];
    for (final s in [AppLifecycleState.resumed, AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      binding.handleAppLifecycleStateChanged(s);
    }
    await pumpEventQueue();
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      binding.handleAppLifecycleStateChanged(s);
    }
    expect(args('series').last, {
      'titles': {'1': 'Title 1', '4': 'Title 4'},
      'muted': [1],
    });
  });

  test('the mark moves when the count changes on screen, and starts at 0 with nothing unread', () async {
    updates.unread = [];
    final c = await running();
    expect(args('seen'), [
      {'id': 0},
    ]);
    updates.unread = [51, 50];
    await c.read(unreadNotificationCountProvider.notifier).refresh();
    await pumpEventQueue();
    expect(args('seen').last, {'id': 51});
  });

  group('the switch', () {
    test('asks iOS, is kept, and a refusal leaves it off', () async {
      final c = await make(on: false);
      final n = c.read(chapterNoticesProvider.notifier);
      await n.setOn(true);
      expect(c.read(chapterNoticesProvider), (on: true, refused: false));
      expect(c.read(sharedPrefsProvider).getBool(ChapterNoticesNotifier.prefsKey), isTrue);
      await n.setOn(false);
      granted = false;
      await n.setOn(true);
      expect(c.read(chapterNoticesProvider), (on: false, refused: true));
      expect(c.read(sharedPrefsProvider).getBool(ChapterNoticesNotifier.prefsKey), isFalse);
    });

    test('a permission withdrawn in iPhone Settings is noticed', () async {
      granted = false;
      final c = await make();
      c.listen(chapterNoticesProvider, (_, __) {});
      await pumpEventQueue();
      expect(c.read(chapterNoticesProvider), (on: true, refused: true));
    });

    test('without the native side the switch reports a failure', () async {
      messenger.setMockMethodCallHandler(channel, null);
      final c = await make(on: false);
      await expectLater(c.read(chapterNoticesProvider.notifier).setOn(true), throwsStateError);
      expect(c.read(chapterNoticesProvider).on, isFalse);
    });
  });

  group('a tapped notification', () {
    Future<(ProviderContainer, GoRouter)> app(WidgetTester t, {String at = '/'}) async {
      final router = GoRouter(
        initialLocation: at,
        routes: [GoRoute(path: '/:rest(.*)', builder: (_, s) => Text('at ${s.uri}', textDirection: TextDirection.ltr))],
      );
      addTearDown(router.dispose);
      final c = await make(router: router);
      await t.pumpWidget(UncontrolledProviderScope(container: c, child: MaterialApp.router(routerConfig: router)));
      c.listen(chapterNoticeTapProvider, (_, __) {});
      await t.pumpAndSettle();
      return (c, router);
    }

    Future<void> tapped() => messenger.handlePlatformMessage(channel.name, channel.codec.encodeMethodCall(const MethodCall('tapped')), (_) {});

    testWidgets('that started the app waits for the session, then opens the series', (t) async {
      tap = {'source': 'src', 'series': 'a/b'};
      final (c, router) = await app(t, at: '/splash');
      expect(tap, isNotNull);
      signIn(c, 'one');
      await t.pumpAndSettle();
      expect(find.text('at /sources/src/series/a%2Fb'), findsOneWidget);
      expect(router.canPop(), isFalse);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('opens the series over the current page, and Updates for the summary', (t) async {
      final (c, router) = await app(t);
      signIn(c, 'one');
      await t.pumpAndSettle();
      tap = {'source': 'src', 'series': 'k'};
      unawaited(tapped());
      await t.pumpAndSettle();
      expect(find.text('at /sources/src/series/k'), findsOneWidget);
      expect(router.canPop(), isTrue);
      tap = {};
      unawaited(tapped());
      await t.pumpAndSettle();
      expect(find.text('at /updates'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });
  });
}
