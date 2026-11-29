import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/core/error/app_error.dart';
import 'package:manhwamaniacs/features/ai/providers/ai_providers.dart';
import 'package:manhwamaniacs/features/auth/providers/session_end_reason_provider.dart';
import 'package:manhwamaniacs/features/circle/providers/circle_providers.dart';
import 'package:manhwamaniacs/features/collections/providers/collection_detail_provider.dart';
import 'package:manhwamaniacs/features/collections/providers/collections_provider.dart';
import 'package:manhwamaniacs/features/collections/providers/shared_collections_provider.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/swipe_outbox.dart';
import 'package:manhwamaniacs/features/library/providers/bookmarks_provider.dart';
import 'package:manhwamaniacs/features/library/providers/daily_goal_provider.dart';
import 'package:manhwamaniacs/features/library/providers/dashboard_providers.dart';
import 'package:manhwamaniacs/features/library/providers/genre_weights_provider.dart';
import 'package:manhwamaniacs/features/library/providers/history_pages_provider.dart';
import 'package:manhwamaniacs/features/library/providers/intelligence_providers.dart';
import 'package:manhwamaniacs/features/library/providers/library_list_provider.dart';
import 'package:manhwamaniacs/features/library/providers/numbers_providers.dart';
import 'package:manhwamaniacs/features/library/providers/series_detail_provider.dart';
import 'package:manhwamaniacs/features/library/providers/tags_provider.dart';
import 'package:manhwamaniacs/features/onboarding/providers/onboarding_providers.dart';
import 'package:manhwamaniacs/features/profiles/providers/profiles_providers.dart';
import 'package:manhwamaniacs/features/settings/providers/settings_provider.dart';
import 'package:manhwamaniacs/features/updates/providers/updates_provider.dart';

/// Every provider whose data is scoped to the active reading profile.
///
/// When the active profile changes (via the picker ceremony or the app-bar
/// switcher chip) these must be dropped so profile B never renders profile A's
/// follows, progress, bookmarks, library, collections, history or the mature
/// preference. Most are `autoDispose`, so invalidating them while unwatched is a
/// harmless no-op; the next screen that reads one refetches with the new
/// `X-Profile-Id` header.
///
/// Kept as a top-level list (mirroring `metadataCacheInvalidators`) so the exact
/// set is auditable and testable without triggering a real profile switch.
final List<void Function(Ref ref)> profileScopedInvalidators = [
  // Follows + update notifications.
  (ref) => ref.invalidate(updatesProvider),
  // Continue-reading / dashboard rails. (`homeFeedProvider` is not listed: it watches the active
  // profile, so it rebuilds by itself, and invalidating a provider that depends on the notifier that
  // is switching would be a circular dependency.)
  (ref) => ref.invalidate(continueReadingProvider),
  // Library lists + search results.
  (ref) => ref.invalidate(libraryListProvider),
  (ref) => ref.invalidate(searchListProvider),
  // The profile's tags. (The Cinematic shelf's `shelfProvider`, `shelfCountsProvider` and
  // `shelfContinueProvider` are not listed: they watch the profile-scoped query, content mode and
  // hidden rows, so they rebuild by themselves, and invalidating a provider that depends on the
  // notifier that is switching would be a circular dependency.)
  (ref) => ref.invalidate(tagsProvider),
  // Reading intelligence surfaces.
  (ref) => ref.invalidate(statisticsProvider),
  // The Numbers, The Annual and their per-profile range (cinematic 9.2).
  (ref) => ref.invalidate(numbersScopeProvider),
  (ref) => ref.invalidate(numbersSnapshotProvider),
  (ref) => ref.invalidate(numbersStatisticsProvider),
  // The You hub's goal ring (glass 8.24).
  (ref) => ref.invalidate(activeDailyGoalMinutesProvider),
  (ref) => ref.invalidate(dailyGoalProvider),
  (ref) => ref.invalidate(annualProvider),
  (ref) => ref.invalidate(annualIndexProvider),
  (ref) => ref.invalidate(statsRangeProvider),
  (ref) => ref.invalidate(recommendationsProvider),
  (ref) => ref.invalidate(worldRecommendationsProvider),
  (ref) => ref.invalidate(readingHistoryProvider),
  (ref) => ref.invalidate(historyPagesProvider),
  (ref) => ref.invalidate(genreWeightsProvider),
  // Cards dismissed with Not for me live for the app session, per profile.
  (ref) => ref.invalidate(dismissedPicksProvider),
  // The onboarding catalog and its similar-seed answers (per profile and gate).
  (ref) => ref.invalidate(onboardingCatalogProvider),
  (ref) => ref.invalidate(similarSeedsProvider),
  // Discover for me's unsent swipes: a request carries whichever profile is active when it goes, so
  // a swipe still waiting after a switch would land on the wrong reader. (The deck and the
  // interview are autoDispose and leave with their screen.)
  (ref) => ref.invalidate(swipeOutboxProvider),
  // Bookmarks.
  (ref) => ref.invalidate(bookmarksProvider),
  // Per-series detail (progress/bookmark state, and the `is_followed` /
  // `follow_tracker_id` the local series page seeds its Follow button from —
  // follows are per (user, profile), so profile A's must never seed B's
  // button) — family, all instances.
  (ref) => ref.invalidate(seriesDetailProvider),
  // Collections list + open collection detail.
  (ref) => ref.invalidate(collectionsProvider),
  (ref) => ref.invalidate(collectionDetailProvider),
  // Per-profile mature-content preference.
  (ref) => ref.invalidate(matureContentProvider),
  // The Circle: members, feed, reactions, letters, sharing, shared shelves (per profile).
  (ref) => ref.invalidate(circleMembersProvider),
  (ref) => ref.invalidate(circleMemberProvider),
  (ref) => ref.invalidate(recipientsProvider),
  (ref) => ref.invalidate(circleFeedProvider),
  (ref) => ref.invalidate(circleSeriesProvider),
  (ref) => ref.invalidate(chapterReactionsProvider),
  (ref) => ref.invalidate(lettersProvider),
  (ref) => ref.invalidate(sharingProvider),
  (ref) => ref.invalidate(sharedCollectionsProvider),
  (ref) => ref.invalidate(sharedShelfDetailProvider),
  // Glass (mobile/43): the recommend sheet's members, Sent letters and the friend sheet's Recent.
  (ref) => ref.invalidate(seriesMembersProvider),
  (ref) => ref.invalidate(sentLettersProvider),
  (ref) => ref.invalidate(memberFeedProvider),
  // NOTE: the Downloads queue is intentionally NOT here. Downloads are an
  // account-level (per-user) queue on the backend — the Download model is keyed
  // by user_id only, has no profile_id column, and the profile-scoping migration
  // deliberately omits it. Switching profiles must not drop the downloads cache,
  // so do not add ref.invalidate(downloadsProvider) to this list.
];

/// Drop every profile-scoped cache. Called when the active profile changes.
void invalidateProfileScopedProviders(Ref ref) {
  for (final invalidate in profileScopedInvalidators) {
    invalidate(ref);
  }
}

/// True when [error] is the backend's per-profile guard rejecting a mutation
/// because no (or a foreign) profile was in scope: 400 `profile_required` or
/// 404 `profile_not_found`.
bool isProfileScopeError(AppError error) =>
    error is ApiError &&
    (error.code == 'profile_required' || error.code == 'profile_not_found');

/// If [error] is a per-profile guard rejection, drop the stale selection and
/// close the session gate so the router redirects back to the profile picker
/// (mirroring the 401 session-expiry recovery). Returns whether it handled the
/// error, so callers can skip a generic snackbar when the picker is taking over.
bool recoverFromProfileScopeError(WidgetRef ref, AppError error) {
  if (!isProfileScopeError(error)) return false;
  ref.read(sessionEndReasonProvider.notifier).state = SessionEndReason.profileGone;
  ref.read(activeProfileProvider.notifier).clear();
  ref.read(profileSessionReadyProvider.notifier).reset();
  // Force a fresh profile list so a rejected/foreign profile can't keep the
  // picker rendering the stale (kept-alive) list and loop on the same error.
  ref.invalidate(profilesProvider);
  return true;
}
