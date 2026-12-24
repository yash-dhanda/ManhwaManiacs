import 'package:dio/dio.dart' show Options;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/core/network/api_image.dart';
import 'package:manhwamaniacs/core/network/cover_cache_manager.dart';
import 'package:manhwamaniacs/core/network/request_limiter.dart' show RequestPriority;
import 'package:manhwamaniacs/features/profiles/providers/profiles_providers.dart';
import 'package:manhwamaniacs/features/sources/services/cover_prefetcher.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';

/// The app's one [CoverPrefetcher]. Rebuilt when the profile changes, because the list follows that profile's 18+ switch.
final coverPrefetcherProvider = Provider<CoverPrefetcher>(
  (ref) {
    final profile = ref.watch(activeProfileProvider);
    final tokens = ref.watch(authTokenStoreProvider);
    var alive = true;
    ref.onDispose(() => alive = false);
    return CoverPrefetcher(
      fetchList: () async {
        final base = ref.read(apiBaseUrlProvider);
        final response = await ref.read(dioProvider).get<Map<String, dynamic>>(
              '/sources/covers',
              options: Options(extra: {'mm.priority': RequestPriority.p3}),
            );
        return [
          for (final path in (response.data?['covers'] as List<dynamic>? ?? const []).whereType<String>())
            if (path.endsWith('/cover')) coverUrlAtWidth(resolveApiResourceUrl(base, path), kPrefetchCoverWidth),
        ];
      },
      savedUrls: CoverCacheManager.instance.savedUrls,
      save: (url) => CoverCacheManager.instance.downloadFile(
        url,
        authHeaders: apiImageHttpHeaders(tokens.token, profileId: profile?.id) ?? const {},
      ),
      mayRun: () =>
          alive && profile != null && tokens.token != null && WidgetsBinding.instance.lifecycleState != AppLifecycleState.paused,
    );
  },
  name: 'coverPrefetcher',
);
