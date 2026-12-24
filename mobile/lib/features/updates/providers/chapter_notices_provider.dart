import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/features/auth/models/auth_state.dart';
import 'package:manhwamaniacs/features/auth/providers/auth_controller.dart';
import 'package:manhwamaniacs/features/auth/utils/route_guard.dart';
import 'package:manhwamaniacs/features/downloads/utils/mature_filter.dart';
import 'package:manhwamaniacs/features/library/models/followed_series.dart';
import 'package:manhwamaniacs/features/library/utils/all_followed.dart';
import 'package:manhwamaniacs/features/profiles/providers/notify_enabled_provider.dart';
import 'package:manhwamaniacs/features/profiles/providers/profiles_providers.dart';
import 'package:manhwamaniacs/features/updates/models/update_notification.dart';
import 'package:manhwamaniacs/features/updates/providers/unread_count_provider.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';
import 'package:manhwamaniacs/shared/providers/repository_providers.dart';
import 'package:manhwamaniacs/skins/contract.g.dart';
import 'package:manhwamaniacs/skins/skins.dart';

/// Dart side of `ios/Runner/ChapterNotifier.swift`, which looks for new chapters while the app is in the background.
const _channel = MethodChannel('mm/chapter_notifier');

bool get _supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

/// Null off iOS and wherever nothing answers.
Future<T?> _call<T>(String method, [Object? args]) async {
  if (!_supported) return null;
  try {
    return await _channel.invokeMethod<T>(method, args);
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

/// [refused]: iOS does not let the app post notifications.
typedef ChapterNotices = ({bool on, bool refused});

/// The switch "Notifications on this iPhone": per device, off by default.
final chapterNoticesProvider = NotifierProvider<ChapterNoticesNotifier, ChapterNotices>(ChapterNoticesNotifier.new, name: 'chapterNotices');

class ChapterNoticesNotifier extends Notifier<ChapterNotices> {
  static const prefsKey = 'mm.notices.on';

  bool _alive = false;

  @override
  ChapterNotices build() {
    _alive = true;
    ref.onDispose(() => _alive = false);
    if (_supported) {
      // The permission can change in iPhone Settings at any time.
      final life = AppLifecycleListener(onResume: _check);
      ref.onDispose(life.dispose);
      scheduleMicrotask(_check);
    }
    return (on: ref.watch(sharedPrefsProvider).getBool(prefsKey) ?? false, refused: false);
  }

  Future<void> _check() async {
    if (!_alive || !(state.on || state.refused)) return;
    final allowed = await _call<bool>('allowed') ?? true;
    if (_alive) state = (on: state.on, refused: !allowed);
  }

  /// Turning it on asks iOS first; a refusal leaves it off.
  Future<void> setOn(bool on) async {
    if (on) {
      final granted = await _call<bool>('requestPermission');
      if (granted == null) throw StateError('No chapter notifier on this device');
      if (!granted) {
        state = (on: false, refused: true);
        return;
      }
    }
    await ref.read(sharedPrefsProvider).setBool(prefsKey, on);
    state = (on: on, refused: false);
  }

  Future<void> openSettings() => _call<void>('openSettings');
}

/// The titles that may stand on a lock screen, by followed id. A series left out (18+) is announced without its name, and
/// so is one the phone has not heard of.
Map<String, String> noticeTitles(Iterable<FollowedSeries> followed) => {
      for (final s in followed)
        if (!isMatureLocal(resolvedRating: s.rating, matureOverride: s.matureOverride, contentRating: s.contentRating, sourceMature: false)) '${s.id}': s.title,
    };

/// Moves the "already announced" mark past [unread], which the app is showing. Ignored while the notices are off.
Future<void> markChaptersSeen(Iterable<UpdateNotification> unread) =>
    _call<void>('seen', {'id': unread.fold(0, (newest, n) => max(newest, n.id))});

/// Keeps the native side's server, token, profile, titles and mark up to date, and wipes them whenever nothing may be
/// announced: the switch or the profile's own one is off, or nobody is signed in.
final chapterNoticesSyncProvider = Provider<void>((ref) {
  if (!_supported) return;
  final auth = ref.watch(authControllerProvider);
  // The session is still being restored: what the phone holds stays good.
  if (auth is AuthUnknown) return;
  final token = ref.read(authTokenStoreProvider).token;
  final profileId = ref.watch(activeProfileProvider.select((p) => p?.id));
  final on = ref.watch(chapterNoticesProvider.select((n) => n.on));
  // A session that is not to be kept on the phone is not kept for this either.
  final signedIn = auth is AuthAuthenticated && token != null && !AuthController.sessionOnly;
  if (!on || !signedIn || profileId == null || !ref.watch(notifyEnabledProvider)) {
    unawaited(_call<void>('clear'));
    return;
  }
  // The requests below must carry this profile's id.
  ref.watch(profileHeaderSyncProvider);
  var alive = true;
  ref.onDispose(() => alive = false);
  unawaited(
    _call<void>('configure', {
      'baseUrl': ref.watch(apiBaseUrlProvider).replaceFirst(RegExp(r'/+$'), ''),
      'token': token,
      'profileId': profileId,
    }),
  );

  Future<void> seen() async {
    final r = await ref.read(updatesRepositoryProvider).listNotifications(unreadOnly: true);
    if (alive && r.isOk) await markChaptersSeen(r.value);
  }

  Future<void> series() async {
    final r = await listAllFollowed(ref.read(libraryRepositoryProvider));
    if (!alive || r.isErr) return;
    await _call<void>('series', {
      'titles': noticeTitles(r.value),
      'muted': [for (final s in r.value) if (!s.notify) s.id],
    });
  }

  unawaited(seen());
  unawaited(series());
  ref.listen<int>(unreadNotificationCountProvider, (_, count) {
    if (count > 0) unawaited(seen());
  });
  // Follows, bells and 18+ marks changed during the visit; iOS leaves a few seconds for this.
  final life = AppLifecycleListener(onPause: series);
  ref.onDispose(life.dispose);
}, name: 'chapterNoticesSync',);

/// Opens what a tapped notification is about, once there is a session and a profile to open it with: the native side
/// keeps the tap until it is asked for.
final chapterNoticeTapProvider = Provider<void>((ref) {
  if (!_supported) return;
  final signedIn = ref.watch(authControllerProvider.select((a) => a is AuthAuthenticated));
  final profile = ref.watch(activeProfileProvider.select((p) => p != null));
  if (!signedIn || !profile) return;
  var alive = true;
  ref.onDispose(() => alive = false);

  Future<void> open() async {
    if (!alive) return;
    final tap = await _call<Map<Object?, Object?>>('takeTap');
    if (tap == null || !alive) return;
    final router = ref.read(skinRouterProvider);
    final source = tap['source'], series = tap['series'];
    if (source is! String || series is! String) {
      router.go(Routes.updates());
    } else if (router.routerDelegate.currentConfiguration.uri.path == kSplashHoldPath) {
      // Still on the splash: nothing to go back to yet.
      router.go(Routes.feature(source, series));
    } else {
      unawaited(router.push<void>(Routes.feature(source, series)));
    }
  }

  _channel.setMethodCallHandler((call) async {
    if (call.method == 'tapped') await open();
  });
  unawaited(open());
}, name: 'chapterNoticeTap',);
