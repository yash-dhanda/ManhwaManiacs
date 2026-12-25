import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/core/network/api_image.dart';
import 'package:manhwamaniacs/core/network/cover_cache_manager.dart';
import 'package:manhwamaniacs/core/storage/profile_scoped_key.dart';
import 'package:manhwamaniacs/features/auth/models/auth_state.dart';
import 'package:manhwamaniacs/features/auth/providers/auth_controller.dart';
import 'package:manhwamaniacs/features/circle/utils/dispatch.dart' show chapterLabel;
import 'package:manhwamaniacs/features/content_mode/content_mode.dart';
import 'package:manhwamaniacs/features/content_mode/content_mode_controller.dart';
import 'package:manhwamaniacs/features/downloads/providers/downloads_scope.dart';
import 'package:manhwamaniacs/features/downloads/providers/mature_gate_provider.dart';
import 'package:manhwamaniacs/features/downloads/utils/mature_filter.dart';
import 'package:manhwamaniacs/features/home/utils/continue_hidden.dart';
import 'package:manhwamaniacs/features/library/models/continue_reading_item.dart';
import 'package:manhwamaniacs/features/library/models/followed_series.dart';
import 'package:manhwamaniacs/features/library/providers/dashboard_providers.dart';
import 'package:manhwamaniacs/features/library/utils/all_followed.dart';
import 'package:manhwamaniacs/features/library/utils/followed_series_cache.dart';
import 'package:manhwamaniacs/features/novels/providers/novels_gate_provider.dart';
import 'package:manhwamaniacs/features/profiles/providers/profiles_providers.dart';
import 'package:manhwamaniacs/features/sources/providers/sources_provider.dart';
import 'package:manhwamaniacs/features/sources/services/cover_prefetcher.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';
import 'package:manhwamaniacs/shared/providers/repository_providers.dart';
import 'package:manhwamaniacs/skins/contract.g.dart';

/// The scheme of the widget's own links. Only the widget sends them, so it is registered nowhere.
const String kWidgetLinkScheme = 'maniacs';

/// The medium widget shows three.
const int _shown = 3;

/// Dart side of `ReadingWidgetBridge.swift`.
class ReadingWidgetChannel {
  const ReadingWidgetChannel([this._channel = const MethodChannel('mm/reading_widget')]);
  final MethodChannel _channel;

  Future<T?> _call<T>(String method, [Object? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// False when the app was signed without a container it shares with the widget.
  Future<bool> available() async => await _call<bool>('available') ?? false;

  Future<void> update(List<Map<String, Object>> series) => _call<void>('update', {'series': series});
}

final readingWidgetChannelProvider = Provider<ReadingWidgetChannel>((ref) => const ReadingWidgetChannel());

/// Whether this device has a widget to fill.
final readingWidgetAvailableProvider = FutureProvider<bool>(
  (ref) async => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS && await ref.watch(readingWidgetChannelProvider).available(),
  name: 'readingWidgetAvailable',
);

const _maturePrefix = 'mm.widget.mature.';

/// "Show 18+ series in the widget", per profile, off by default.
class ReadingWidgetMatureController extends Notifier<bool> {
  String _key({required bool watch}) => profileScopedKey(ref, prefix: _maturePrefix, deviceKey: '${_maturePrefix}device', watch: watch);

  @override
  bool build() => ref.watch(sharedPrefsProvider).getBool(_key(watch: true)) ?? false;

  Future<void> set(bool value) async {
    state = value;
    await ref.read(sharedPrefsProvider).setBool(_key(watch: false), value);
  }
}

final readingWidgetMatureProvider = NotifierProvider<ReadingWidgetMatureController, bool>(ReadingWidgetMatureController.new, name: 'readingWidgetMature');

/// The file of a cover on this phone, fetched once if it is not there yet; null when it cannot be had.
final readingWidgetCoverProvider = Provider<Future<String?> Function(String url)>((ref) => (url) async {
      final base = ref.read(apiBaseUrlProvider);
      final headers = isApiResourceUrl(base, url) ? apiImageHttpHeaders(ref.read(authTokenStoreProvider).token, profileId: ref.read(activeProfileProvider)?.id) : null;
      try {
        final file = await CoverCacheManager.instance
            .getSingleFile(coverUrlAtWidth(resolveApiResourceUrl(base, url), kPrefetchCoverWidth), headers: headers ?? const {})
            .timeout(const Duration(seconds: 10));
        return file.path;
      } catch (_) {
        return null;
      }
    },);

/// Whose list the widget may show: null while the session is still being restored, empty for nobody.
final _scopeProvider = Provider<String?>((ref) {
  if (ref.watch(authControllerProvider.select((a) => a is AuthUnknown))) return null;
  final scope = ref.watch(activeDownloadsScopeIdProvider);
  if (scope == null) return '';
  return ref.watch(matureGateOpenProvider) && ref.watch(readingWidgetMatureProvider) ? '$scope+18' : scope;
});

typedef _Filled = ({String scope, List<Map<String, Object>> series});

final _seriesProvider = FutureProvider.autoDispose<_Filled?>((ref) async {
  final scope = ref.watch(_scopeProvider);
  if (scope == null || scope.isEmpty) return null;
  final hidden = ref.watch(continueHiddenProvider);
  final cover = ref.watch(readingWidgetCoverProvider);
  ref.watch(sourceModeIndexProvider);
  ref.watch(profileHeaderSyncProvider);
  // A profile switch names the new profile first and drops the old one's rows a moment later.
  await Future<void>.delayed(Duration.zero);
  // shortcut: 18+ rows are dropped from the newest 8, so eight of them in a row leave the widget empty; ask for more rows if that is ever seen.
  var rows = filterHidden(await ref.watch(continueReadingProvider.future), hidden);
  if (!scope.endsWith('+18')) rows = await _withoutMature(ref, rows);
  rows = rows.take(_shown).toList();
  final novels = await _novelSources(ref, rows);
  final covers = await Future.wait([for (final r in rows) r.coverUrl == null ? Future<String?>.value() : cover(r.coverUrl!)]);
  return (
    scope: scope,
    series: [
      for (final (i, r) in rows.indexed)
        {
          'title': r.title ?? 'Continue',
          'chapter': r.chapterNumber == null ? '' : 'Chapter ${chapterLabel(r.chapterNumber!)}',
          'progress': r.progressPct.clamp(0.0, 1.0).toDouble(),
          'link': _link(r, novel: novels.contains(r.sourceId)),
          if (covers[i] case final path?) 'cover': path,
        },
    ],
  );
});

String _link(ContinueReadingItem r, {required bool novel}) {
  final page = {'page': r.lastPage > 1 ? r.lastPage : null};
  return '$kWidgetLinkScheme://${novel ? Routes.novel(r.sourceId, r.seriesKey, r.chapterKey, page) : Routes.reader(r.sourceId, r.seriesKey, r.chapterKey, page)}';
}

/// Keeps the rows known not to be 18+. The rows carry no rating, so it comes from the followed list: the copy on the
/// phone, or the server's when a row is missing from it. A row neither knows is left out.
Future<List<ContinueReadingItem>> _withoutMature(Ref ref, List<ContinueReadingItem> rows) async {
  final scope = ref.read(activeDownloadsScopeIdProvider);
  if (scope == null) return const [];
  Map<(String, String), bool> ratings(Iterable<FollowedSeries> follows) => {
        for (final s in follows)
          (s.sourceId, s.seriesKey): isMatureLocal(resolvedRating: s.rating, matureOverride: s.matureOverride, contentRating: s.contentRating, sourceMature: false),
      };
  var known = ratings(readCachedFollowedSeries(ref.read(sharedPrefsProvider), followedSeriesCacheKeyFor(scope)));
  if (rows.any((r) => !known.containsKey((r.sourceId, r.seriesKey)))) {
    final all = await listAllFollowed(ref.read(libraryRepositoryProvider));
    if (all.isOk) known = ratings(all.value);
  }
  return [for (final r in rows) if (known[(r.sourceId, r.seriesKey)] == false) r];
}

/// The sources of [rows] that serve novels, waiting for the listing when one of them is not known yet.
Future<Set<String>> _novelSources(Ref ref, List<ContinueReadingItem> rows) async {
  if (!await ref.read(novelsGateProvider.future)) return const {};
  if (rows.any((r) => !ref.read(sourceModeIndexProvider).containsKey(r.sourceId))) {
    try {
      await ref.read(sourcesListProvider.future);
    } catch (_) {
      // An unknown source reads as manga, as everywhere in the app.
    }
  }
  final index = ref.read(sourceModeIndexProvider);
  return {for (final r in rows) if (index[r.sourceId] == ContentMode.novel) r.sourceId};
}

const _scopeKey = 'mm.widget.scope';

/// Keeps the widget filled while something listens (`ReadingWidgetGate`).
final readingWidgetSyncProvider = Provider.autoDispose<void>((ref) {
  if (ref.watch(readingWidgetAvailableProvider).valueOrNull != true) return;
  final channel = ref.watch(readingWidgetChannelProvider);
  final prefs = ref.watch(sharedPrefsProvider);
  String? sent;
  void send(List<Map<String, Object>> series) {
    final json = jsonEncode(series);
    if (json == sent) return;
    sent = json;
    unawaited(channel.update(series));
  }

  // Stored, so a list left by another profile or by a signed-out session also goes at the next launch.
  ref.listen(_scopeProvider, (_, scope) {
    if (scope == null || scope == prefs.getString(_scopeKey)) return;
    unawaited(prefs.setString(_scopeKey, scope));
    send(const []);
  }, fireImmediately: true,);
  // A failed fetch leaves the last list standing.
  ref.listen(_seriesProvider, (_, next) {
    final filled = next.valueOrNull;
    if (next.isLoading || next.hasError || filled == null || filled.scope != ref.read(_scopeProvider)) return;
    send(filled.series);
  }, fireImmediately: true,);
}, name: 'readingWidgetSync',);
