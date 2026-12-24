import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/settings/providers/settings_provider.dart';

/// Which client caches each 18+-gated backend service feeds.
///
/// This is the map the audit kept finding broken: the toggle dropped sources,
/// browse and search, and left the library shelf, bookmarks, updates and OCR
/// holding adult rows — on a `StatefulShellRoute.indexedStack` the Library tab
/// is never torn down while the reader is in Settings, so `autoDispose` does
/// not save it. Flipping the switch and handing over the phone showed the same
/// covers as before.
///
/// Every key must be in [kMatureGatedBackendServices] and every value must
/// appear in `matureScopedInvalidators`, so a new gated endpoint cannot be
/// added without deciding what it invalidates on the client.
const Map<String, List<String>> _providersByService = {
  'circle_service': [
    'circleMembersProvider',
    'circleMemberProvider',
    'recipientsProvider',
    'circleFeedProvider',
    'circleSeriesProvider',
    'chapterReactionsProvider',
    'lettersProvider',
    'sharedCollectionsProvider',
    'sharedShelfDetailProvider',
    // Glass (mobile/43): the recommend sheet's members, Sent letters and a friend's feed.
    'seriesMembersProvider',
    'sentLettersProvider',
    'memberFeedProvider',
  ],
  'bookmark_service': ['bookmarksProvider'],
  'browse_service': [
    'sourceBrowseProvider',
    'sourceBrowseModesProvider',
    'searchListProvider',
    'sourcesHealthProvider',
    'popularFirstPageProvider',
  ],
  'followed_series_service': [
    'libraryListProvider',
    'seriesDetailProvider',
    'continueReadingProvider',
    'collectionsProvider',
    'collectionDetailProvider',
    // The Cinematic shelf: its page, counts and Continue cuttings, and the tags on its rows.
    'shelfProvider',
    'shelfCountsProvider',
    'shelfContinueProvider',
    'tagsProvider',
  ],
  // Tonight's feed: the server composes it per gate state and the Home provider is dropped with it.
  'home_service': ['homeFeedProvider'],
  'ocr_ingest_service': ['ocrSearchProvider', 'ocrCoverageProvider'],
  // A series' own positions, read back by the source and book pages.
  'progress_service': ['sourceSeriesServerProgressProvider'],
  'reading_stats_service': [
    'statisticsProvider',
    // The Numbers and The Annual (mobile/21).
    'numbersStatisticsProvider',
    'annualProvider',
    'annualIndexProvider',
    'recommendationsProvider',
    'worldRecommendationsProvider',
    'genreWeightsProvider',
    'readingHistoryProvider',
    'historyPagesProvider',
  ],
  'source_cache_service': ['sourcesListProvider'],
  'source_pin_service': ['sourcePinsProvider'],
  // The last AI suggestion answer was picked from a gate-filtered shelf, so it
  // is as stale as any other cached list when the switch flips. Availability
  // is not listed: it reports a key and a counter, neither gated.
  'suggestion_service': ['suggestionsProvider'],
  'discover_feed': ['deckControllerProvider'],
  // The titles an iPhone notice may show leave the phone's store with the same switch.
  'update_service': ['updatesProvider', 'chapterNoticesSyncProvider'],
};

/// Downloads and narration saves are filtered by the gate on read (mobile-downloads), not by a
/// backend service, so they are claimed here rather than in [_providersByService].
const List<String> _localGated = [
  'downloadedSeriesProvider',
  'downloadedShelfProvider',
  'activeDownloadQueueProvider',
  'activeDownloadCountProvider',
  'seriesChapterDownloadStatusProvider',
  'seriesNarrationStatusProvider',
  'seriesActiveChapterProgressProvider',
  'savedNarrationProvider',
  'unplayableNarrationSavesProvider',
];

/// The providers `matureScopedInvalidators` actually drops, read out of the
/// source: a `void Function(Ref)` cannot be asked what it invalidates.
Set<String> _declaredInvalidations() {
  final source =
      File('lib/features/settings/providers/settings_provider.dart')
          .readAsStringSync();
  final start = source.indexOf('matureScopedInvalidators = [');
  expect(start, isNot(-1), reason: 'the invalidator list was renamed');
  final end = source.indexOf('\n];', start);
  expect(end, isNot(-1), reason: 'the invalidator list is unterminated');
  final body = source.substring(start, end);
  return RegExp(r'ref(?:\.container)?\.invalidate\((\w+)\)')
      .allMatches(body)
      .map((match) => match.group(1)!)
      .toSet();
}

void main() {
  group('mature-gated invalidation', () {
    test('every gated backend service names the caches it feeds', () {
      expect(_providersByService.keys.toSet(), kMatureGatedBackendServices);
    });

    test('every named cache is actually invalidated on a toggle', () {
      final declared = _declaredInvalidations();
      for (final entry in _providersByService.entries) {
        for (final provider in entry.value) {
          expect(
            declared,
            contains(provider),
            reason: '${entry.key} is 18+-gated but $provider survives the '
                'toggle, so its screen keeps rendering the old answer',
          );
        }
      }
    });

    test('the filtered downloads and narration providers are invalidated', () {
      expect(_declaredInvalidations(), containsAll(_localGated));
    });

    test('the invalidator list has no providers nobody claimed', () {
      final claimed = {..._providersByService.values.expand((e) => e), ..._localGated};
      expect(
        _declaredInvalidations().difference(claimed),
        isEmpty,
        reason: 'an invalidator with no gated service behind it is either '
            'unnecessary or the service map is out of date',
      );
    });

    test('the audited service list still matches the backend', () {
      // Runs from `mobile/`; skipped in a checkout that has no backend.
      final services = Directory('../backend/services');
      if (!services.existsSync()) return;

      final gated = <String>{
        for (final entity in services.listSync())
          if (entity is File && entity.path.endsWith('.py'))
            if (entity.readAsStringSync().contains('content_rating'))
              entity.uri.pathSegments.last.replaceAll('.py', ''),
      };

      // Gated on the server but no client cache to drop yet: the Wrapped payload
      // (annual_service) is fetched fresh per open, and no client reads
      // the taste catalogue (taste_service) yet.
      const noClientCache = {'annual_service', 'taste_service'};
      expect(
        gated.difference(noClientCache),
        kMatureGatedBackendServices,
        reason: 'a service started (or stopped) filtering on the 18+ gate; '
            'decide which client caches it feeds before shipping it',
      );
    });
  });
}
