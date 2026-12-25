import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;

import 'package:dio/dio.dart' show DioException;
import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, defaultTargetPlatform, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/core/error/app_error.dart';
import 'package:manhwamaniacs/core/network/interceptors/busy_retry_interceptor.dart' show withoutAutoRetry;
import 'package:manhwamaniacs/core/network/network_connectivity.dart';
import 'package:manhwamaniacs/core/time/locked_until.dart';
import 'package:manhwamaniacs/core/utils/result.dart';
import 'package:manhwamaniacs/features/downloads/models/chapter_identity.dart';
import 'package:manhwamaniacs/features/downloads/models/saved_chapter.dart';
import 'package:manhwamaniacs/features/downloads/models/storage_cap.dart';
import 'package:manhwamaniacs/features/downloads/providers/downloads_scope.dart';
import 'package:manhwamaniacs/features/downloads/providers/mature_gate_provider.dart';
import 'package:manhwamaniacs/features/downloads/providers/retention_maintenance_provider.dart';
import 'package:manhwamaniacs/features/downloads/providers/storage_settings_provider.dart';
import 'package:manhwamaniacs/features/downloads/queue/download_constants.dart';
import 'package:manhwamaniacs/features/downloads/queue/download_request_gate.dart';
import 'package:manhwamaniacs/features/downloads/services/chapter_page_fetcher.dart';
import 'package:manhwamaniacs/features/downloads/services/device_storage_info.dart';
import 'package:manhwamaniacs/features/downloads/store/downloads_store.dart';
import 'package:manhwamaniacs/features/novels/models/novel_audio_format.dart';
import 'package:manhwamaniacs/features/novels/models/novel_chapter.dart';
import 'package:manhwamaniacs/features/novels/novel_text/novel_text_index.dart';
import 'package:manhwamaniacs/features/novels/providers/saved_audio_provider.dart';
import 'package:manhwamaniacs/features/reader/models/chapter_manifest.dart';
import 'package:manhwamaniacs/features/settings/providers/settings_provider.dart' show wifiOnlyDownloadsProvider;
import 'package:manhwamaniacs/shared/providers/core_providers.dart' show sharedPrefsProvider;
import 'package:manhwamaniacs/shared/providers/repository_providers.dart';
import 'package:shared_preferences/shared_preferences.dart' show SharedPreferences;
import 'package:sqflite/sqflite.dart' show DatabaseException;

/// Why the queue isn't actively fetching right now.
enum DownloadQueuePauseReason {
  /// Nothing queued, or actively downloading.
  none,

  /// No active `(user, profile)` session — nothing to download into.
  noScope,

  /// The app is off screen and nothing keeps it running (on an iPhone
  /// `BackgroundDownloads` does while it can). The queue resumes automatically
  /// the moment the app is foregrounded again.
  backgrounded,

  /// The ~1.5 GB free-space floor — independent of the user's cap, always
  /// enforced.
  freeSpaceFloor,

  /// The user's configured storage cap.
  cap,

  /// The user tapped Pause. The only reason that survives backgrounding and
  /// relaunch-free resumes untouched — every other one clears itself as soon
  /// as its condition lifts, and this one must not.
  userPaused,
}

/// Live progress of ONE chapter in the batch in flight (see [DownloadQueueState.live]).
class ChapterLiveProgress {
  const ChapterLiveProgress({
    required this.identity,
    required this.rowId,
    this.pagesDone = 0,
    this.pageTotal = 0,
    this.bytesDone = 0,
    this.bytesPerSec = 0,
    this.sampledBytes = 0,
    this.basePages = 0,
  });

  final ChapterIdentity identity;
  final int rowId;

  /// Pages saved so far and the chapter's total; [pageTotal] is 0 until the manifest is known.
  final int pagesDone;
  final int pageTotal;

  /// Bytes saved so far for this chapter this session.
  final int bytesDone;

  /// Smoothed speed, refreshed about once a second.
  final double bytesPerSec;

  /// [bytesDone] as of the last speed sample (the baseline the next sample diffs against).
  final int sampledBytes;

  /// Pages already on disk when this session started the chapter (a resumed chapter), so the size
  /// estimate divides [bytesDone] by only the pages fetched this session.
  final int basePages;

  double? get fraction => pageTotal > 0 ? (pagesDone / pageTotal).clamp(0.0, 1.0) : null;

  int? get estimatedTotalBytes =>
      (pagesDone - basePages > 0 && pageTotal > 0) ? (bytesDone / (pagesDone - basePages) * (pageTotal - basePages)).round() : null;

  ChapterLiveProgress copyWith({
    int? pagesDone,
    int? pageTotal,
    int? bytesDone,
    double? bytesPerSec,
    int? sampledBytes,
    int? basePages,
  }) {
    return ChapterLiveProgress(
      identity: identity,
      rowId: rowId,
      pagesDone: pagesDone ?? this.pagesDone,
      pageTotal: pageTotal ?? this.pageTotal,
      bytesDone: bytesDone ?? this.bytesDone,
      bytesPerSec: bytesPerSec ?? this.bytesPerSec,
      sampledBytes: sampledBytes ?? this.sampledBytes,
      basePages: basePages ?? this.basePages,
    );
  }
}

class DownloadQueueState {
  const DownloadQueueState({
    this.isDownloading = false,
    this.pauseReason = DownloadQueuePauseReason.none,
    this.currentChapter,
    this.pagesDone = 0,
    this.pageTotal = 0,
    this.activeChapterCount = 0,
    this.queueRevision = 0,
    this.pacedUntil,
    this.heldReasons = const {},
    this.live = const [],
  });

  /// Chapters the queue is leaving alone for now, with the line the Downloads screens show in place of "Waiting" (an early-access
  /// chapter: "Opens at 7:45 PM"). Not failures: the rows stay queued and the chapters after them go on.
  final Map<ChapterIdentity, String> heldReasons;

  /// When the 30 s cool-down after the bulk bucket refused a request ends; null when the queue is not being paced. Read by the
  /// Glass Queue tab's "Waiting n s: the server is pacing downloads" countdown.
  final DateTime? pacedUntil;

  /// One entry per chapter in flight, in batch order; an entry goes the moment its chapter finishes,
  /// fails or is cancelled, and the list is empty whenever the loop is paused, stopped or idle.
  final List<ChapterLiveProgress> live;

  /// Combined speed of every chapter in [live].
  double get totalBytesPerSec {
    var sum = 0.0;
    for (final c in live) {
      sum += c.bytesPerSec;
    }
    return sum;
  }

  /// True only while a page fetch is actually in flight — distinct from
  /// "has queued work", which the Downloads screen reads straight from the
  /// store instead (queued rows persist across app restarts; this flag does
  /// not).
  final bool isDownloading;
  final DownloadQueuePauseReason pauseReason;

  /// The chapter whose progress this state reports — the **lead** of the batch
  /// in flight, not the only member of it. With
  /// [downloadConcurrencyProvider] above one, siblings download alongside it;
  /// [activeChapterCount] is how many, and their rows read `downloading` in
  /// the store. Only the lead moves [pagesDone] so the bar stays monotonic
  /// instead of two workers taking turns overwriting each other's count.
  final ChapterIdentity? currentChapter;

  /// Pages of [currentChapter] already on disk, and how many it has in total.
  /// Both zero when nothing is downloading. [pageTotal] is 0 until the
  /// manifest lands, which is exactly the window where the UI should show an
  /// indeterminate bar rather than a misleading "0 of 0".
  final int pagesDone;
  final int pageTotal;

  /// How many chapters are mid-download right now, [currentChapter] included.
  /// 0 when idle, 1 on the serial setting. Exists so the UI can say that more
  /// is happening than the one chapter it has room to draw a bar for.
  final int activeChapterCount;

  /// Bumped on every change to *which rows exist and in what state* — a
  /// chapter queued, completed, failed or cancelled — and deliberately **not**
  /// on page-by-page progress.
  ///
  /// The store-backed providers (the downloads list, the per-series
  /// breakdown, the device byte total) re-query on this rather than on the
  /// whole state, so a 40-page chapter costs them one refresh instead of
  /// forty. Widgets that want the live page counter watch the state itself.
  final int queueRevision;

  bool get isPaused => pauseReason != DownloadQueuePauseReason.none;

  /// True when the pause is something the user can act on from the Downloads
  /// screen, as opposed to a transient state the queue clears by itself.
  bool get isBlocked =>
      pauseReason == DownloadQueuePauseReason.cap ||
      pauseReason == DownloadQueuePauseReason.freeSpaceFloor ||
      pauseReason == DownloadQueuePauseReason.userPaused;

  DownloadQueueState copyWith({
    bool? isDownloading,
    DownloadQueuePauseReason? pauseReason,
    ChapterIdentity? currentChapter,
    bool clearCurrentChapter = false,
    int? pagesDone,
    int? pageTotal,
    int? activeChapterCount,
    int? queueRevision,
    DateTime? pacedUntil,
    bool clearPacedUntil = false,
    Map<ChapterIdentity, String>? heldReasons,
    List<ChapterLiveProgress>? live,
  }) {
    return DownloadQueueState(
      isDownloading: isDownloading ?? this.isDownloading,
      pauseReason: pauseReason ?? this.pauseReason,
      currentChapter:
          clearCurrentChapter ? null : (currentChapter ?? this.currentChapter),
      pagesDone: pagesDone ?? this.pagesDone,
      pageTotal: pageTotal ?? this.pageTotal,
      activeChapterCount: activeChapterCount ?? this.activeChapterCount,
      queueRevision: queueRevision ?? this.queueRevision,
      pacedUntil: clearPacedUntil ? null : (pacedUntil ?? this.pacedUntil),
      heldReasons: heldReasons ?? this.heldReasons,
      live: live ?? this.live,
    );
  }
}

enum _ChapterOutcome {
  completed,
  failed,
  cancelled,
  pausedFloor,
  pausedCap,
  pausedUser,
  pausedBackground,

  /// An early-access chapter that is not open yet: left queued, no try spent, the rest of the queue goes on.
  held,
}

/// The download queue engine (spec §3): fetch manifest,
/// fetch pages at concurrency [kPageFetchConcurrency], write blobs, resume by
/// skipping pages already on disk, bounded retry, and hard-stop at the
/// free-space floor / storage cap without ever dropping a queued chapter or
/// touching an unread one.
///
/// Chapters are taken a batch at a time — [downloadConcurrencyProvider] wide —
/// and run concurrently, but every guard is still per chapter and unchanged:
/// each has its own row, its own retry bound, its own completeness check, and
/// re-checks the free-space floor, the storage cap, a pause and a cancel
/// between page chunks. A sibling failing, or being cancelled mid-flight,
/// costs that chapter and nothing else.
///
/// What the setting does *not* do is raise the request rate: every outbound
/// call goes through one [DownloadRequestGate] of [kQueueRequestConcurrency]
/// slots shared by the whole batch, so widening the batch overlaps the dead
/// time between chapters — manifest round trips, retry backoffs, blob writes —
/// rather than multiplying what lands on the server.
///
/// A durable queue, not an in-memory one: every "queued" row lives in
/// `saved_chapters` the instant [enqueueChapter] returns, so a kill mid-run
/// loses at most the current page — never the fact that a chapter was asked
/// for. [resumePendingOnLaunch] re-discovers that work on the next start.
///
/// Deliberately operates on whichever store `downloadsStoreProvider` reports
/// *right now* on every loop pass, rather than a store captured once: a
/// profile switch mid-download simply pauses that profile's queue (its rows
/// stay `queued`/`downloading`, resumed next time that profile — or a fresh
/// launch — reaches it) rather than juggling two profiles' fetches at once.
class DownloadQueueController extends Notifier<DownloadQueueState> {
  bool _foreground = true;
  bool _userPaused = false;
  final _working = ValueNotifier(false);
  bool get _loopRunning => _working.value;

  /// True from the moment a pass starts until it ends, the time spent asking for page lists and waiting out a retry included
  /// ([DownloadQueueState.isDownloading] is about pages in flight only).
  ValueListenable<bool> get working => _working;
  bool _kickPending = false;
  Future<void>? _activeRun;

  /// Mutable per-chapter progress of the batch in flight, keyed by row id, in batch order. Page
  /// callbacks only mutate these (cheap); [_emitLive] publishes them to [state].
  final Map<int, ChapterLiveProgress> _liveByRow = {};
  Timer? _speedTimer;

  /// Row ids the user cancelled while the loop still owned their writes. See
  /// [cancelChapter] for why the deletion is deferred to the loop.
  final Set<int> _cancelledRowIds = {};

  /// Row ids of the batch currently mid-download. What [cancelChapter] tests
  /// to decide whether it may delete inline — the loop owns these rows' writes
  /// until it clears them, and with a batch wider than one that is no longer
  /// the same question as "is this the chapter on the progress bar".
  final Set<int> _inFlightRowIds = {};

  /// Rows the 18+ gate closed on while they were fetching: stopped like a cancel, but kept
  /// (partial pages included) and put back to `queued` at their old position.
  final Set<int> _gateAbortedRowIds = {};

  /// The chapters of the batch in flight, by row id, so the gate listener can tell which of them
  /// are 18+ without a store round trip.
  final Map<int, bool> _inFlightMature = {};

  /// The one ceiling every outbound call in this queue passes through, shared
  /// across the whole batch so the user's chapter setting cannot multiply it.
  final DownloadRequestGate _gate =
      DownloadRequestGate(kQueueRequestConcurrency);

  /// Novel chapter text fetched ahead of the loop by [_primeNovelWindow],
  /// waiting for the pass that owns its row. Entries are removed as they are
  /// consumed, so this holds at most one window (a few tens of kilobytes of
  /// prose) and never a whole book.
  final Map<ChapterIdentity, NovelChapter> _novelWindow = {};

  /// How many chapters the next window asks for. Starts at the compiled-in
  /// guess and is replaced by the server's own `max_chapters` on the first
  /// success, or shrunk if the server rejects the batch as too large — so the
  /// stride is the deployment's, not the app's.
  int _novelWindowSize = kNovelWindowChapters;

  /// Chapter manifests fetched ahead of the loop by [_primeManifestWindow],
  /// waiting for the pass that owns their row. Held in memory only and never
  /// written to the store — see [_downloadOneChapter] for why a manifest that
  /// outlives the run that fetched it is not trustworthy.
  final Map<ChapterIdentity, ChapterManifest> _manifestWindow = {};

  /// [_novelWindowSize]'s counterpart for `POST /reader/chapters/manifest`.
  /// Separate because the two endpoints are capped by two separate settings
  /// server-side, so one deployment can raise one and not the other.
  int _manifestWindowSize = kManifestWindowChapters;

  /// When the queue may next spend a token on the shared `bulk` bucket, or
  /// null when it is free. Set by [_blockBulkWindows].
  DateTime? _bulkWindowBlockedUntil;

  /// Until when the server asked for quiet after a page answered 429, or null. One instant for the whole queue: the limit is
  /// per client, so every page fetch in flight waits on it instead of each running into the same 429 in turn.
  DateTime? _rateLimitedUntil;

  /// Early-access chapters left alone until their instant (plus [kLockRetryGrace]), by chapter. In memory only: the row has no
  /// place for a "not before" and a migration is not worth it, so a restart simply asks for the chapter once more, which
  /// answers 423 again and re-arms the hold.
  final Map<ChapterIdentity, ({DateTime until, String reason})> _held = {};
  Timer? _holdTimer;

  /// Set when the owner is gone (profile switch, sign-out, container teardown). The store it read is closed with it, so no pass
  /// starts or goes on, and no wait or timer of the queue's acts, after this.
  bool _disposed = false;

  /// For a chapter whose instant has passed yet still answers 423 (the source is late, or this clock runs ahead): the instant it
  /// named and the wait before it is asked again, doubling per answer. Cleared when the chapter opens or names another instant.
  final Map<ChapterIdentity, ({DateTime instant, Duration wait})> _lockBackoff = {};

  /// The clock, the sleeper and the timer factory behind every wait this queue does on purpose — **test-only** seams, so a test
  /// can move time itself.
  @visibleForTesting
  DateTime Function() clock = DateTime.now;
  @visibleForTesting
  Future<void> Function(Duration) sleep = Future<void>.delayed;
  @visibleForTesting
  Timer Function(Duration, void Function()) createTimer = Timer.new;

  /// Awaits the current processing pass, if one is running — **test-only**.
  /// Production callers must never await the queue draining: `enqueueChapter`
  /// et al. are deliberately fire-and-forget so the UI stays responsive while
  /// the reactive [DownloadQueueState] reports progress.
  @visibleForTesting
  Future<void> debugWaitUntilIdle() => _activeRun ?? Future<void>.value();

  @override
  DownloadQueueState build() {
    // The 1s speed sampler must not outlive the controller (a disposed
    // container with a live periodic timer leaks and fails test teardown).
    ref.onDispose(_stopSpeedTimer);
    // A pass with no store stops at `noScope`, and nothing else would ever
    // start the next one: on a cold launch the lifecycle gate's first kick
    // lands before sign-in has resolved, and switching back to a profile with
    // pending rows kicks nothing at all. So a store appearing — or changing
    // to another scope's — is itself a reason to look for work. The store,
    // not the scope id, because it is what the loop reads and what tests pin.
    //
    // `listen`, never `watch`, here and below: a rebuild would reset the
    // pause flag, the in-flight bookkeeping and the prefetched windows.
    ref.onDispose(() {
      _disposed = true;
      _holdTimer?.cancel();
      _holdTimer = null;
    });
    ref.listen<DownloadsStore?>(downloadsStoreProvider, (previous, next) {
      if (next == null || identical(previous, next)) return;
      if (!_foreground || _userPaused) return;
      unawaited(_kick());
    });
    // The queue follows the 18+ gate silently: closing it stops a running chapter of a now-hidden
    // series (pages kept, back to queued), reopening kicks the queue so those resume.
    ref.listen<bool>(matureGateOpenProvider, (previous, next) {
      if (previous == next) return;
      if (next) {
        if (_foreground && !_userPaused) unawaited(Future.microtask(_kick));
        return;
      }
      for (final rowId in _inFlightRowIds) {
        if (_inFlightMature[rowId] ?? false) {
          _gateAbortedRowIds.add(rowId);
          _cancelledRowIds.add(rowId);
        }
      }
    });
    // Raising (or lifting) the cap is the remedy the cap pause tells the user
    // to reach for; the loop re-checks the cap itself, so a kick that is still
    // over it simply pauses again with the same reason.
    ref.listen<StorageCap>(storageCapProvider, (previous, next) {
      if (previous != next) retryAfterStorageChange();
    });
    return const DownloadQueueState();
  }

  /// Restarts a queue that stopped at the storage cap or the free-space floor
  /// once the user has done something about it — deleted downloads, run
  /// "Free up space", or changed the cap. Both pauses only clear on a fresh
  /// pass, and without this one arrives only when the app is next brought to
  /// the foreground.
  ///
  /// Deliberately doesn't clear the pause reason itself: the pass re-checks
  /// every guard and sets whichever still applies. A deliberate pause is left
  /// alone, as it is everywhere else.
  ///
  /// Also bumps [DownloadQueueState.queueRevision]: rows were removed, so every
  /// store-backed list (saved shelf, queue, statuses, byte totals) must re-read
  /// even when no pass runs.
  void retryAfterStorageChange() {
    _bumpRevision();
    if (_userPaused) return;
    unawaited(_kick());
  }

  /// Marks a chapter for download and (re)starts the loop if it was idle.
  /// A no-op with no active scope — the caller's UI should already be
  /// hiding the download affordance in that case.
  Future<void> enqueueChapter({
    required ChapterIdentity id,
    double? chapterNumber,
    String? title,
    String? seriesTitle,
    DownloadKind kind = DownloadKind.manga,
    bool automatic = false,
  }) async {
    final store = ref.read(downloadsStoreProvider);
    if (store == null) return;
    _markAutomatic([id], automatic: automatic);
    await store.ensureQueued(
      id: id,
      chapterNumber: chapterNumber,
      title: title,
      seriesTitle: seriesTitle,
      kind: kind,
    );
    _bumpRevision();
    unawaited(_kick());
    if (seriesTitle == null) unawaited(_fillMissingSeriesTitles(store, {(sourceId: id.sourceId, seriesKey: id.seriesKey)}));
  }

  /// Queues every chapter in [chapters] — "Download series". Sequential
  /// `await`s rather than `Future.wait`: each call is a single fast insert,
  /// and running them one at a time keeps insertion order equal to queue
  /// order (`created_at`).
  ///
  /// One revision bump for the whole batch, not one per chapter: queueing a
  /// 200-chapter series must cost the store-backed lists a single refresh.
  Future<void> enqueueChapters(Iterable<ChapterQueueRequest> chapters, {bool automatic = false}) async {
    final store = ref.read(downloadsStoreProvider);
    if (store == null) return;
    _markAutomatic([for (final c in chapters) c.id], automatic: automatic);
    for (final chapter in chapters) {
      // One row that cannot be written must not drop the rest of the batch or skip the kick below.
      try {
        await store.ensureQueued(
          id: chapter.id,
          chapterNumber: chapter.chapterNumber,
          title: chapter.title,
          seriesTitle: chapter.seriesTitle,
          kind: chapter.kind,
        );
      } catch (_) {
        // That chapter simply is not queued; the next "Download" tap retries it.
      }
    }
    _bumpRevision();
    unawaited(_kick());
    final untitled = {
      for (final c in chapters)
        if (c.seriesTitle == null) (sourceId: c.id.sourceId, seriesKey: c.id.seriesKey),
    };
    if (untitled.isNotEmpty) unawaited(_fillMissingSeriesTitles(store, untitled));
  }

  /// The reader's download buttons and "Save the next chapter" queue with no series title.
  /// Best effort: one series lookup per untitled series, written to its untitled rows.
  Future<void> _fillMissingSeriesTitles(DownloadsStore store, Set<SeriesIdentity> series) async {
    for (final s in series) {
      try {
        if (await store.hasSeriesTitle(s)) continue;
        final r = await ref.read(sourcesRepositoryProvider).getSeries(s.sourceId, s.seriesKey);
        if (r.isErr) continue;
        if (await store.fillSeriesTitle(s, r.value.title) > 0) _bumpRevision();
      } catch (_) {
        // Offline or disposed: the key stays the label until the next queue of this series.
      }
    }
  }

  /// Resets a failed chapter to `queued` and restarts the loop.
  /// `ensureQueued` already implements the reset — same call, named for the
  /// UI's "Retry" affordance.
  Future<void> retryChapter(ChapterIdentity id) => enqueueChapter(id: id);

  /// Re-discovers any `queued`/`downloading` rows left over from a previous
  /// run (a kill mid-chapter, or the app simply being closed) and resumes
  /// them. Safe to call repeatedly (a no-op once nothing is pending).
  void resumePendingOnLaunch() => unawaited(_kick());

  /// Holds the queue until [resume]. Queued rows are untouched — this is a
  /// pause, never a cancel — and the chapter mid-flight stops at its next
  /// page-chunk boundary with everything already fetched left on disk.
  void pause() {
    if (_userPaused) return;
    _userPaused = true;
    // Drop the tracker too, or the next speed tick would republish stale rows while paused.
    _liveByRow.clear();
    state = state.copyWith(
      isDownloading: false,
      pauseReason: DownloadQueuePauseReason.userPaused,
      live: const [],
    );
  }

  void resume() {
    if (!_userPaused) return;
    _userPaused = false;
    state = state.copyWith(pauseReason: DownloadQueuePauseReason.none);
    unawaited(_kick());
  }

  /// Drops [id] from the queue and removes whatever it had already written.
  ///
  /// Cancelling a chapter the loop is *currently* fetching cannot delete its
  /// rows here: pages already in flight would insert `saved_pages` rows
  /// pointing at a chapter row that no longer exists, leaking the blob
  /// refcounts those rows hold. So that case is flagged and the loop performs
  /// the deletion itself once that chapter's worker lands — which it does
  /// whether or not its siblings are still fetching.
  Future<void> cancelChapter(ChapterIdentity id) async {
    _dropOrderKey(id);
    final store = ref.read(downloadsStoreProvider);
    if (store == null) return;
    final chapter = await store.getChapter(id);
    if (chapter == null) return;

    if (_loopRunning && _inFlightRowIds.contains(chapter.rowId)) {
      _cancelledRowIds.add(chapter.rowId);
      _bumpRevision();
      return;
    }
    await store.deleteDownload(id);
    _bumpRevision();
  }

  /// Clears every chapter that is queued, mid-download or failed. Completed
  /// downloads are untouched — this empties the queue, it does not delete the
  /// user's library.
  Future<void> cancelAll() async {
    final store = ref.read(downloadsStoreProvider);
    if (store == null) return;
    _novelWindow.clear();
    _manifestWindow.clear();
    for (final chapter in await store.unfinishedChapters(
      hideMature: !ref.read(matureGateOpenProvider),
    )) {
      await cancelChapter(chapter.identity);
    }
  }

  /// Toggled by the app-lifecycle gate. Backgrounding pauses the loop before
  /// its next network call; foregrounding restarts it — unless the user
  /// paused it by hand, which outlives a trip to the home screen.
  void setForeground(bool foreground) {
    if (_foreground == foreground) return;
    _foreground = foreground;
    if (foreground) {
      if (_userPaused) return;
      // A pass that was still winding down when the app left keeps running into this return (the kick below
      // only marks it to go round again), so the state it was shown in is put back here.
      if (_loopRunning) {
        state = state.copyWith(isDownloading: true, pauseReason: DownloadQueuePauseReason.none);
      }
      unawaited(_kick());
    } else {
      if (_userPaused) return;
      _liveByRow.clear();
      state = state.copyWith(
        isDownloading: false,
        pauseReason: DownloadQueuePauseReason.backgrounded,
        live: const [],
      );
    }
  }

  // The user's queue priority (glass 8.22 Queue tab, drag to prioritise): an ordered list of chapter keys persisted per
  // `(user, profile)` scope. Chapters named in it start first, in that order; the rest keep the store's order.
  String? _orderKeyPrefs() {
    try {
      final scope = ref.read(activeDownloadsScopeIdProvider);
      return scope == null ? null : 'mm.downloads.queue-order.$scope';
    } catch (_) {
      return null; // a container disposed mid-loop has no stored priority
    }
  }

  static String _orderKey(ChapterIdentity id) => '${id.sourceId}|${id.seriesKey}|${id.chapterKey}';

  List<String> _readOrder() {
    final key = _orderKeyPrefs();
    if (key == null) return const [];
    try {
      return ref.read(sharedPrefsProvider).getStringList(key) ?? const [];
    } catch (_) {
      return const []; // a container without preferences has no stored priority
    }
  }

  void _writeOrder(List<String> order) {
    final key = _orderKeyPrefs();
    if (key == null) return;
    final SharedPreferences prefs;
    try {
      prefs = ref.read(sharedPrefsProvider);
    } catch (_) {
      return;
    }
    if (order.isEmpty) {
      prefs.remove(key);
    } else {
      prefs.setStringList(key, order);
    }
  }

  // Chapters queued automatically (new-chapter auto-download, "Save the next chapter"), per scope.
  // They wait for Wi-Fi while "Download on Wi-Fi only" is on, and auto-download never queues
  // one of them twice, so removing or cancelling it sticks. A manual queue takes a key out.
  String? _autoKeyPrefs() {
    try {
      final scope = ref.read(activeDownloadsScopeIdProvider);
      return scope == null ? null : 'mm.downloads.auto-queued.$scope';
    } catch (_) {
      return null;
    }
  }

  /// `'source series chapter'` keys of every chapter queued automatically in this scope.
  Set<String> autoQueuedKeys() {
    final key = _autoKeyPrefs();
    if (key == null) return const {};
    try {
      return {...?ref.read(sharedPrefsProvider).getStringList(key)};
    } catch (_) {
      return const {};
    }
  }

  static String autoQueuedKey(ChapterIdentity id) => '${id.sourceId} ${id.seriesKey} ${id.chapterKey}';

  void _markAutomatic(Iterable<ChapterIdentity> ids, {required bool automatic}) {
    final key = _autoKeyPrefs();
    if (key == null) return;
    final SharedPreferences prefs;
    try {
      prefs = ref.read(sharedPrefsProvider);
    } catch (_) {
      return;
    }
    final list = [...?prefs.getStringList(key)];
    var changed = false;
    for (final id in ids) {
      changed = list.remove(autoQueuedKey(id)) || changed;
      if (automatic) {
        list.add(autoQueuedKey(id));
        changed = true;
      }
    }
    if (!changed) return;
    // ponytail: bounded list, oldest dropped; 500 is far past what auto-download queues between reads.
    prefs.setStringList(key, list.length > 500 ? list.sublist(list.length - 500) : list);
  }

  /// Online and on Wi-Fi, best effort: a platform without the plugin (tests) counts as both.
  Future<({bool online, bool wifi})> _network() async {
    try {
      final c = ref.read(networkConnectivityProvider);
      return (online: await c.isOnline(), wifi: await c.isOnWifi());
    } catch (_) {
      return (online: true, wifi: true);
    }
  }

  void _dropOrderKey(ChapterIdentity id) {
    final order = _readOrder();
    if (order.contains(_orderKey(id))) _writeOrder([for (final k in order) if (k != _orderKey(id)) k]);
  }

  /// [rows] (queued, downloading or failed) in the order the loop takes them: the persisted priority list first, then the rest in
  /// their given order. Keys of chapters no longer in [rows] (finished, cancelled) are pruned from the stored list.
  List<SavedChapter> applyQueueOrder(List<SavedChapter> rows) {
    final order = _readOrder();
    if (order.isEmpty) return rows;
    final byKey = {for (final r in rows) _orderKey(r.identity): r};
    final kept = [for (final k in order) if (byKey.containsKey(k)) k];
    if (kept.length != order.length) _writeOrder(kept);
    final first = [for (final k in kept) byKey[k]!];
    final firstKeys = kept.toSet();
    return [...first, for (final r in rows) if (!firstKeys.contains(_orderKey(r.identity))) r];
  }

  /// Moves [id] to [newIndex] of the queue as [applyQueueOrder] shows it (`0` starts next). The whole visible order is stored, so
  /// chapters the user never dragged keep their place around the moved one.
  Future<void> moveInQueue(ChapterIdentity id, int newIndex) async {
    final store = ref.read(downloadsStoreProvider);
    if (store == null) return;
    final rows = applyQueueOrder(await store.unfinishedChapters(hideMature: !ref.read(matureGateOpenProvider)));
    final keys = [for (final r in rows) _orderKey(r.identity)];
    final key = _orderKey(id);
    if (!keys.remove(key)) return;
    keys.insert(newIndex.clamp(0, keys.length), key);
    _writeOrder(keys);
    _bumpRevision();
    if (_foreground && !_userPaused) unawaited(_kick());
  }

  void _bumpRevision() =>
      state = state.copyWith(queueRevision: state.queueRevision + 1);

  Future<void> _kick() {
    if (_disposed) return Future<void>.value();
    if (_loopRunning) {
      // The running pass may already have read an empty queue and be about to
      // exit; it runs once more instead of stranding whatever was just queued.
      _kickPending = true;
      return _activeRun ?? Future<void>.value();
    }
    _working.value = true;
    final run = () async {
      try {
        do {
          _kickPending = false;
          await _processLoop();
        } while (_kickPending && !_disposed);
      } catch (e) {
        // A pass that ran into its owner going away (disposed, or the store closed underneath it) just ends.
        if (!_disposed && !_isClosedStoreError(e)) rethrow;
      } finally {
        _working.value = false;
      }
    }();
    _activeRun = run;
    return run;
  }

  bool _isClosedStoreError(Object error) => error is DatabaseException && error.isDatabaseClosedError();

  Future<void> _processLoop() async {
    while (true) {
      if (_disposed) return;
      if (_userPaused) {
        state = state.copyWith(
          isDownloading: false,
          pauseReason: DownloadQueuePauseReason.userPaused,
          activeChapterCount: 0,
          live: const [],
        );
        return;
      }

      if (!_foreground) {
        state = state.copyWith(
          isDownloading: false,
          pauseReason: DownloadQueuePauseReason.backgrounded,
          clearCurrentChapter: true,
          activeChapterCount: 0,
          live: const [],
        );
        return;
      }

      final store = ref.read(downloadsStoreProvider);
      if (store == null) {
        state = state.copyWith(
          isDownloading: false,
          pauseReason: DownloadQueuePauseReason.noScope,
          clearCurrentChapter: true,
          activeChapterCount: 0,
          live: const [],
        );
        return;
      }

      final pending = applyQueueOrder(await store.pendingChapters(hideMature: !ref.read(matureGateOpenProvider)));
      if (pending.isEmpty) {
        // Nothing left to hand them to; a window kept past here would be
        // content for chapters the user has since cancelled.
        _novelWindow.clear();
        _manifestWindow.clear();
        state = state.copyWith(
          isDownloading: false,
          pauseReason: DownloadQueuePauseReason.none,
          clearCurrentChapter: true,
          pagesDone: 0,
          pageTotal: 0,
          activeChapterCount: 0,
          live: const [],
        );
        return;
      }

      final floorBlocked = await _isBelowFreeSpaceFloor();
      if (floorBlocked) {
        state = state.copyWith(
          isDownloading: false,
          pauseReason: DownloadQueuePauseReason.freeSpaceFloor,
          activeChapterCount: 0,
          live: const [],
        );
        return;
      }

      final capBlocked = await _isAtOrOverCap();
      if (capBlocked) {
        state = state.copyWith(
          isDownloading: false,
          pauseReason: DownloadQueuePauseReason.cap,
          activeChapterCount: 0,
          live: const [],
        );
        return;
      }

      // Offline, or only automatic chapters left while "Wi-Fi only" is on and the phone is not:
      // the rows stay queued (no retries burnt) and the loop idles until a connection change,
      // a resume or a new queue kicks it again.
      final network = await _network();
      var runnable = pending;
      if (network.online && !network.wifi && ref.read(wifiOnlyDownloadsProvider)) {
        final auto = autoQueuedKeys();
        runnable = [for (final c in pending) if (!auto.contains(autoQueuedKey(c.identity))) c];
      }
      _pruneHolds(pending);
      runnable = [for (final c in runnable) if (!_held.containsKey(c.identity)) c];
      if (!network.online || runnable.isEmpty) {
        state = state.copyWith(
          isDownloading: false,
          pauseReason: DownloadQueuePauseReason.none,
          clearCurrentChapter: true,
          activeChapterCount: 0,
          live: const [],
        );
        return;
      }

      // The user's setting is read fresh each pass rather than watched: a
      // change takes effect on the next batch instead of disturbing chapters
      // already in flight.
      final width = ref.read(downloadConcurrencyProvider).chapters;
      final taken = runnable.take(width).toList();

      // Claimed before the priming awaits below, not after: a cancel that
      // lands in that gap must be deferred to this loop like any other, or it
      // deletes a row the batch is about to start writing into.
      _inFlightRowIds.addAll(taken.map((chapter) => chapter.rowId));
      for (final chapter in taken) {
        _inFlightMature[chapter.rowId] = chapter.mature ?? false;
      }

      // The queue was read before the free-space, cap and network awaits above, and a cancel that landed
      // during them found nothing claimed and deleted its row on the spot. Those rows are gone: drop them
      // here rather than fetch manifests and pages for chapters the user cancelled. From the claim on, a
      // cancel is deferred, so this check cannot be overtaken.
      final batch = <SavedChapter>[];
      for (final chapter in taken) {
        final row = await store.getChapter(chapter.identity);
        if (row != null && row.rowId == chapter.rowId) {
          batch.add(chapter);
        } else {
          _inFlightRowIds.remove(chapter.rowId);
          _inFlightMature.remove(chapter.rowId);
          _cancelledRowIds.remove(chapter.rowId);
        }
      }
      if (batch.isEmpty) continue;
      final lead = batch.first;

      // Windows are primed here, on the loop, with nothing else in flight —
      // never from inside a worker. Two workers on the same series would
      // otherwise each spend a token on the tightest bucket the server has to
      // fetch overlapping halves of one window.
      for (final chapter in batch) {
        if (chapter.kind.isNovel) {
          await _primeNovelWindow(chapter, pending);
        } else if (!chapter.kind.isAudio) {
          // Narration has no window: one file per chapter, fetched on its
          // own. Treated as manga here it asked for manifests of chapter
          // keys no source has, and the failure rested the bulk bucket for
          // every real manga download queued beside it.
          await _primeManifestWindow(chapter, pending);
        }
      }

      state = state.copyWith(
        isDownloading: true,
        pauseReason: DownloadQueuePauseReason.none,
        currentChapter: lead.identity,
        pagesDone: 0,
        pageTotal: lead.pageCount,
        activeChapterCount: batch.length,
        live: _startLive(batch),
      );
      _startSpeedTimer();

      // Every chapter is awaited even once one of them has decided to stop:
      // a sibling abandoned mid-write is how `saved_pages` rows outlive their
      // chapter. They each see the same pause/cancel flags at their next chunk
      // boundary and come back on their own.
      final List<_ChapterOutcome> outcomes;
      try {
        outcomes = await Future.wait([
          for (final chapter in batch)
            _downloadOneChapter(
              store,
              chapter,
              reportsProgress: chapter.rowId == lead.rowId,
            ).whenComplete(() => _finishLive(chapter.rowId)),
        ]);
      } on Object {
        // An escaped error must not leave frozen rows in the state.
        _liveByRow.clear();
        _emitLive();
        rethrow;
      } finally {
        _stopSpeedTimer();
        _liveByRow.clear();
      }
      _inFlightRowIds.removeAll(batch.map((chapter) => chapter.rowId));
      for (final chapter in batch) {
        _inFlightMature.remove(chapter.rowId);
        if (_gateAbortedRowIds.remove(chapter.rowId)) {
          _cancelledRowIds.remove(chapter.rowId);
          await store.requeueRow(chapter.rowId);
        }
      }

      for (final chapter in batch) {
        // A cancel that landed while this chapter was in flight is honoured
        // whatever its outcome was — including a chapter that finished a
        // moment too late to notice it had been cancelled.
        if (_cancelledRowIds.remove(chapter.rowId)) {
          await store.deleteDownload(chapter.identity);
        }
      }
      // One bump for the batch: the rows' states changed on disk and the
      // store-backed lists need to re-read, but three chapters landing
      // together must not cost them three re-queries.
      _bumpRevision();

      final stop = _stopReason(outcomes);
      if (stop != null) {
        state = state.copyWith(
          isDownloading: false,
          pauseReason: stop,
          activeChapterCount: 0,
          live: const [],
        );
        return;
      }
      // Deliberately no reset here: the next pass either picks a new batch and
      // overwrites this, or leaves through a guard above that zeroes it. A
      // reset between batches would flicker the count to nothing mid-run.
    }
  }

  /// Why the loop should stop, if any chapter in the batch hit something that
  /// stops it. Ordered the way [_processLoop]'s own guards are — a deliberate
  /// pause outranks a disk limit — so the reason the user is shown is the same
  /// one they would get from a fresh pass.
  DownloadQueuePauseReason? _stopReason(List<_ChapterOutcome> outcomes) {
    if (outcomes.contains(_ChapterOutcome.pausedUser)) {
      return DownloadQueuePauseReason.userPaused;
    }
    if (outcomes.contains(_ChapterOutcome.pausedBackground)) {
      return DownloadQueuePauseReason.backgrounded;
    }
    if (outcomes.contains(_ChapterOutcome.pausedFloor)) {
      return DownloadQueuePauseReason.freeSpaceFloor;
    }
    if (outcomes.contains(_ChapterOutcome.pausedCap)) {
      return DownloadQueuePauseReason.cap;
    }
    return null;
  }

  Future<bool> _isBelowFreeSpaceFloor() async {
    final free = await ref.read(deviceStorageInfoProvider).freeSpaceBytes();
    // Undeterminable free space fails open — see DeviceStorageInfo's doc
    // comment: refusing to ever download without a working platform channel
    // would be a worse failure mode than the rare case this floor exists to
    // prevent.
    if (free == null) return false;
    return free < kFreeSpaceFloorBytes;
  }

  Future<bool> _isAtOrOverCap() async {
    final cap = ref.read(storageCapProvider).bytes;
    if (cap == null) return false; // StorageCap.unlimited
    final used = await ref.read(retentionMaintenanceProvider).totalDeviceBytes();
    return used >= cap;
  }

  /// Fetches the manifest, fetches every page not already on disk, and marks
  /// the chapter complete once every page is present. No manifest is ever
  /// PERSISTED and re-used — including on a resumed chapter whose page count
  /// is already known — because manifest page URLs can carry short-lived
  /// signed-proxy query parameters; a copy cached from before an app kill is
  /// not trustworthy for a fresh fetch, only
  /// [DownloadsStore.existingPageNumbers] (what's already safely on disk) is.
  ///
  /// [_primeManifestWindow]'s in-memory window is the one thing that may
  /// supply a manifest this pass did not fetch itself, and it stays on the
  /// right side of that rule: it is never written to the store, it is dropped
  /// whenever the queue empties or is cancelled, and it dies with the process.
  /// A window entry is also consumed exactly once, so should a page URL go
  /// stale anyway, the page retries fail, the chapter is re-queued, and the
  /// next pass fetches a fresh manifest over the network.
  Future<_ChapterOutcome> _downloadOneChapter(
    DownloadsStore store,
    SavedChapter chapter, {
    required bool reportsProgress,
  }) async {
    if (_cancelledRowIds.contains(chapter.rowId)) {
      return _ChapterOutcome.cancelled;
    }
    // Held by the window answer of this very pass, after the batch was already chosen.
    if (_held.containsKey(chapter.identity)) return _ChapterOutcome.held;

    // Prose takes a different fetch and a different blob shape, but the same
    // row, the same retry bound and the same completeness guard — see
    // [_downloadOneNovelChapter].
    if (chapter.kind.isAudio) {
      return _downloadOneAudioChapter(
        store,
        chapter,
        reportsProgress: reportsProgress,
      );
    }
    if (chapter.kind.isNovel) {
      return _downloadOneNovelChapter(
        store,
        chapter,
        reportsProgress: reportsProgress,
      );
    }

    // Already fetched as part of a window. Removed on the way out: a chapter
    // is served from a window exactly once, so a retry after a failed page
    // fetch goes back to the network rather than replaying page URLs that may
    // be the reason the fetch failed.
    var manifest = _manifestWindow.remove(chapter.identity);
    if (manifest == null) {
      final manifestResult = await _gate.run(
        () => withoutAutoRetry(
            () => ref.read(readerRepositoryProvider).manifest(
              sourceId: chapter.sourceId,
              seriesKey: chapter.seriesKey,
              chapterKey: chapter.chapterKey,
            ),
          ),
      );
      if (manifestResult.isErr) {
        final error = manifestResult.error;
        // Early access: not this chapter's failure and not the user's to fix. Its turn comes when it opens.
        if (error is ApiError && error.isChapterLocked) {
          _hold(chapter.identity, error.lockedUntil, error.message);
          return _ChapterOutcome.held;
        }
        return _recordChapterFailure(
          store,
          chapter,
          error.userMessage,
        );
      }
      manifest = manifestResult.value;
    }
    _lockBackoff.remove(chapter.identity);
    if (manifest.pageCount <= 0 || manifest.pages.isEmpty) {
      return _recordChapterFailure(store, chapter, 'This chapter has no pages.');
    }

    await store.updateManifestInfo(
      rowId: chapter.rowId,
      pageCount: manifest.pageCount,
      chapterNumber: manifest.chapterNumber,
    );

    final pauseOutcome = await _fetchMissingPages(
      store,
      chapter.rowId,
      pages: manifest.pages,
      reportsProgress: reportsProgress,
    );
    if (pauseOutcome != null) return pauseOutcome;

    final completed = await store.markCompleteIfAllPagesPresent(chapter.rowId);
    if (completed) return _ChapterOutcome.completed;
    // One or more pages exhausted their own bounded retries — the chapter
    // itself still needs a bound, or a permanently-broken page would leave
    // this chapter `downloading` forever, re-picked by every loop pass.
    return _recordChapterFailure(
      store,
      chapter,
      'Some pages failed to download.',
    );
  }

  String _preparingId(ChapterIdentity text) => preparingId(text.sourceId, text.seriesKey, text.chapterKey);

  void _setPreparing(String id, bool on) {
    try {
      final notifier = ref.read(narrationPreparingProvider.notifier);
      final next = {...notifier.state};
      on ? next.add(id) : next.remove(id);
      notifier.state = next;
    } catch (_) {}
  }

  /// Fetches one novel chapter's text and stores it as a single blob.
  ///
  /// Deliberately the same *shape* as the manga path rather than a parallel
  /// pipeline: one row, `page_count = 1` (one blob, not one page), the same
  /// [_recordChapterFailure] retry bound, and the same
  /// [DownloadsStore.markCompleteIfAllPagesPresent] guard — which for a novel
  /// asks "is the one blob on disk?" and is exactly as load-bearing as it is
  /// for a forty-page chapter.
  ///
  /// There is no page loop, so no free-space/cap re-check mid-chapter: a
  /// chapter of prose is a single small write, and the loop already checked
  /// both immediately before picking this chapter up.
  ///
  /// The text may already be in hand from [_primeNovelWindow] — that is the
  /// only difference a window makes down here. Everything after the fetch is
  /// identical either way, deliberately: a whole-book download is not a
  /// separate pipeline, it is this one with fewer round trips.
  /// One chapter's narration: the opus and the timing map it was rendered
  /// with, stored as the audio row's two blobs.
  ///
  /// Its own row rather than a page on the text row, so the two download,
  /// retry, fail and delete independently — and so a reader is never kept
  /// from a chapter's TEXT while two megabytes of speech arrive.
  ///
  /// The server is asked with the CHAPTER's key, never the row's. The row is
  /// keyed `<chapter>:audio` so it cannot collide with the text row; the
  /// server has never heard of that key and answers 404, which is why every
  /// saved narration used to fail as "not narrated yet".
  ///
  /// The timing map is fetched first and saved with the audio: the reader's
  /// follow-along highlight needs it, there is no network to ask when the
  /// phone is offline, and a later re-render on the server would hand back a
  /// map that no longer matches these bytes.
  ///
  /// The bytes are asked for in the container this phone's player reads —
  /// MP4 on an iPhone, whose player cannot open Ogg at all — and checked
  /// before they are kept. A server that predates the `format` parameter
  /// answers Ogg whatever is asked, and a saved file nothing can play is
  /// worse than a failed save: it says "saved" and then plays nothing.
  ///
  /// Nothing else in the queue learns a new shape: the same request gate, the
  /// same retry bound, the same completeness guard, the same blob store with
  /// its refcounting and storage cap.
  Future<_ChapterOutcome> _downloadOneAudioChapter(
    DownloadsStore store,
    SavedChapter chapter, {
    required bool reportsProgress,
  }) async {
    final text = textIdentity(chapter.identity);
    final timing = await _gate.run(
      () => withoutAutoRetry(
          () => ref.read(novelsRepositoryProvider).audio(
            sourceId: text.sourceId,
            seriesKey: text.seriesKey,
            chapterKey: text.chapterKey,
          ),
        ),
    );
    if (timing.isErr) {
      return _recordChapterFailure(store, chapter, timing.error.userMessage);
    }
    if (!timing.value.available) {
      // The server has no audio for this chapter. Not retryable: waiting will
      // not produce it, and a render has to be asked for.
      return _recordChapterFailure(
        store, chapter, 'This chapter has not been narrated yet.',
      );
    }

    final platform = defaultTargetPlatform;
    // A first request for a format the server has not converted yet answers `503 audio_preparing`
    // with a `Retry-After`: wait it out and ask again instead of failing the save. The chapter reads
    // "Preparing the audio…" meanwhile.
    final preparingId = _preparingId(text);
    var attempts = 0;
    late Result<List<int>> result;
    while (true) {
      result = await _gate.run(
        () => withoutAutoRetry(
            () => ref.read(novelsRepositoryProvider).audioBytes(
              sourceId: text.sourceId,
              seriesKey: text.seriesKey,
              chapterKey: text.chapterKey,
              format: novelAudioFormatFor(platform),
            ),
          ),
      );
      final error = result.isErr ? result.error : null;
      final preparing = error is ApiError && error.statusCode == 503 && error.code == 'audio_preparing';
      if (!preparing || attempts >= kNarrationPrepareRetries || _cancelledRowIds.contains(chapter.rowId)) break;
      attempts++;
      _setPreparing(preparingId, true);
      await Future<void>.delayed(ref.read(narrationPrepareDelayProvider)(error.retryAfter));
    }
    if (attempts > 0) _setPreparing(preparingId, false);
    if (result.isErr) {
      return _recordChapterFailure(store, chapter, result.error.userMessage);
    }
    final bytes = result.value;
    if (bytes.isEmpty) {
      return _recordChapterFailure(
        store, chapter, 'This chapter has not been narrated yet.',
      );
    }
    if (!canPlayNovelAudio(sniffNovelAudioFormat(bytes), platform)) {
      return _recordChapterFailure(
        store, chapter, 'The server sent audio this phone cannot play.',
      );
    }

    await store.updateManifestInfo(
      rowId: chapter.rowId,
      pageCount: DownloadsStore.audioBlobCount,
      chapterNumber: chapter.chapterNumber,
      title: chapter.title,
    );
    _reportPageProgress(chapter.rowId, done: 0, total: DownloadsStore.audioBlobCount, lead: reportsProgress);

    try {
      await store.saveAudio(rowId: chapter.rowId, bytes: bytes);
      await store.saveAudioTiming(
        rowId: chapter.rowId,
        timing: timing.value.toJson(),
      );
    } catch (error) {
      return _recordChapterFailure(store, chapter, 'Could not save the audio.');
    }
    _reportPageProgress(
      chapter.rowId,
      done: DownloadsStore.audioBlobCount,
      total: DownloadsStore.audioBlobCount,
      addBytes: bytes.length,
      lead: reportsProgress,
    );

    if (_cancelledRowIds.contains(chapter.rowId)) {
      return _ChapterOutcome.cancelled;
    }
    final completed = await store.markCompleteIfAllPagesPresent(chapter.rowId);
    if (completed) return _ChapterOutcome.completed;
    return _recordChapterFailure(store, chapter, 'The audio failed to save.');
  }

  Future<_ChapterOutcome> _downloadOneNovelChapter(
    DownloadsStore store,
    SavedChapter chapter, {
    required bool reportsProgress,
  }) async {
    // Already fetched as part of a window (spec R5). Removed on the way out:
    // a chapter is served from a window exactly once, so a retry after a
    // failed WRITE goes back to the network rather than replaying text that
    // may be why the write failed.
    var novel = _novelWindow.remove(chapter.identity);
    if (novel == null) {
      final result = await _gate.run(
        () => withoutAutoRetry(
            () => ref.read(novelsRepositoryProvider).chapter(
              sourceId: chapter.sourceId,
              seriesKey: chapter.seriesKey,
              chapterKey: chapter.chapterKey,
            ),
          ),
      );
      if (result.isErr) {
        return _recordChapterFailure(store, chapter, result.error.userMessage);
      }
      novel = result.value;
    }
    if (novel.paragraphs.isEmpty) {
      return _recordChapterFailure(store, chapter, 'This chapter has no text.');
    }

    await store.updateManifestInfo(
      rowId: chapter.rowId,
      pageCount: 1,
      chapterNumber: novel.chapterNumber,
      title: novel.title,
    );
    _reportPageProgress(chapter.rowId, done: 0, total: 1, lead: reportsProgress);

    var textBytes = 0;
    try {
      final stored = novel.toStoredJson();
      await store.saveNovelText(
        rowId: chapter.rowId,
        chapter: stored,
      );
      try {
        textBytes = utf8.encode(jsonEncode(stored)).length;
      } catch (_) {}
    } catch (error) {
      return _recordChapterFailure(store, chapter, 'Could not save the text.');
    }
    _reportPageProgress(chapter.rowId, done: 1, total: 1, addBytes: textBytes, lead: reportsProgress);

    if (_cancelledRowIds.contains(chapter.rowId)) {
      return _ChapterOutcome.cancelled;
    }
    final completed = await store.markCompleteIfAllPagesPresent(chapter.rowId);
    if (completed) {
      // The on-device text search (mobile/38). Never a reason to fail a finished download.
      try {
        await NovelTextIndex(await store.database).indexChapter(
          sourceId: chapter.sourceId,
          seriesKey: chapter.seriesKey,
          chapterKey: chapter.chapterKey,
          paragraphs: novel.paragraphs,
        );
      } catch (_) {}
      return _ChapterOutcome.completed;
    }
    return _recordChapterFailure(store, chapter, 'The text failed to save.');
  }

  /// Fetches the next window of this book's queued chapters in one round trip
  /// (spec R5: "add download whole series for novels too").
  ///
  /// A novel chapter is kilobytes of text, so a 300-chapter book fetched one
  /// request at a time is almost entirely round-trip overhead. This looks
  /// ahead through the pending rows for chapters of the SAME book, asks for up
  /// to [_novelWindowSize] of them at once, and leaves the answers in
  /// [_novelWindow] for the passes that own those rows.
  ///
  /// Deliberately best-effort and invisible to everything downstream. A window
  /// that fails — offline, rate-limited, the endpoint missing on an older
  /// server — simply leaves the cache empty and every chapter takes the
  /// single-chapter path it always took. Nothing here can fail a download, and
  /// nothing here bypasses a guard: each chapter still gets its own row, its
  /// own retry bound and its own completeness check.
  Future<void> _primeNovelWindow(
    SavedChapter head,
    List<SavedChapter> pending,
  ) async {
    if (_novelWindow.containsKey(head.identity)) return;
    if (_bulkWindowBlocked) return;

    final keys = <String>[];
    for (final row in pending) {
      if (!row.kind.isNovel) continue;
      if (row.sourceId != head.sourceId) continue;
      if (row.seriesKey != head.seriesKey) continue;
      if (_novelWindow.containsKey(row.identity)) continue;
      if (keys.contains(row.chapterKey)) continue;
      keys.add(row.chapterKey);
      if (keys.length >= _novelWindowSize) break;
    }
    if (keys.length < kMinNovelWindowChapters) return;

    final result = await withoutAutoRetry(
        () => ref.read(novelsRepositoryProvider).chapterWindow(
          sourceId: head.sourceId,
          seriesKey: head.seriesKey,
          chapterKeys: keys,
        ),
      );

    if (result.isErr) {
      final error = result.error;
      if (error is ApiError && error.code == 'batch_too_large') {
        // The server's cap is lower than ours. Adopt its number when it says
        // one, otherwise halve — either way the next window fits, and this one
        // falls through to single fetches rather than being lost. A refusal
        // that did NOT shrink us is not a renegotiation, it is a wall: rest
        // the bucket rather than asking the same question every pass.
        final before = _novelWindowSize;
        _novelWindowSize =
            _capFromBatchTooLarge(error, kMinNovelWindowChapters) ??
                (keys.length ~/ 2)
                    .clamp(kMinNovelWindowChapters, _novelWindowSize);
        if (_novelWindowSize >= before) _blockBulkWindows();
        return;
      }
      _blockBulkWindows();
      return;
    }

    final window = result.value;
    if (window.maxChapters >= kMinNovelWindowChapters) {
      _novelWindowSize = window.maxChapters;
    }
    if (window.chapters.isEmpty) {
      // Every key came back an error. Asking again on the next pass would
      // spend a bulk token per chapter — more requests than the single-chapter
      // path this replaces, aimed at the tightest bucket we have.
      _blockBulkWindows();
      return;
    }
    for (final entry in window.chapters.entries) {
      _novelWindow[(
        sourceId: head.sourceId,
        seriesKey: head.seriesKey,
        chapterKey: entry.key,
      )] = entry.value;
    }
  }

  /// Fetches the next window of this series' queued chapters' manifests in one
  /// round trip (`POST /reader/chapters/manifest`).
  ///
  /// "Download this series" is the case this exists for: a 300-chapter series
  /// opens 300 manifest requests before a single page is on disk, and
  /// pipelining those to make it quick is what previously drew a real,
  /// minutes-long 429 from a source. Round trips and rate-limit safety are the
  /// win here — on a warm cache the window is not measurably faster
  /// server-side, because the floor is our own politeness spacing upstream.
  ///
  /// Deliberately best-effort and invisible to everything downstream, exactly
  /// as [_primeNovelWindow] is. A window that fails — offline, rate-limited,
  /// an older server without the endpoint — leaves the cache empty and every
  /// chapter takes the single-chapter path it always took. Nothing here can
  /// fail a download and nothing here bypasses a guard: each chapter still
  /// gets its own row, the concurrency cap, the free-space floor, the storage
  /// cap, pause/resume and its own retry bound.
  Future<void> _primeManifestWindow(
    SavedChapter head,
    List<SavedChapter> pending,
  ) async {
    if (_manifestWindow.containsKey(head.identity)) return;
    if (_bulkWindowBlocked) return;

    final keys = <String>[];
    for (final row in pending) {
      if (row.kind.isNovelSide) continue;
      if (row.sourceId != head.sourceId) continue;
      if (row.seriesKey != head.seriesKey) continue;
      if (_manifestWindow.containsKey(row.identity) || _held.containsKey(row.identity)) continue;
      if (keys.contains(row.chapterKey)) continue;
      keys.add(row.chapterKey);
      if (keys.length >= _manifestWindowSize) break;
    }
    if (keys.length < kMinManifestWindowChapters) return;

    final result = await withoutAutoRetry(
        () => ref.read(readerRepositoryProvider).manifestWindow(
          sourceId: head.sourceId,
          seriesKey: head.seriesKey,
          chapterKeys: keys,
        ),
      );

    if (result.isErr) {
      final error = result.error;
      if (error is ApiError && error.code == 'batch_too_large') {
        final before = _manifestWindowSize;
        _manifestWindowSize =
            _capFromBatchTooLarge(error, kMinManifestWindowChapters) ??
                (keys.length ~/ 2)
                    .clamp(kMinManifestWindowChapters, _manifestWindowSize);
        if (_manifestWindowSize >= before) _blockBulkWindows();
        return;
      }
      _blockBulkWindows();
      return;
    }

    final window = result.value;
    if (window.maxChapters >= kMinManifestWindowChapters) {
      _manifestWindowSize = window.maxChapters;
    }
    for (final entry in window.locked.entries) {
      _hold((sourceId: head.sourceId, seriesKey: head.seriesKey, chapterKey: entry.key), entry.value, window.errors[entry.key] ?? 'Not open yet');
    }
    // A window of nothing but early-access chapters is the server working, not a useless answer.
    if (window.manifests.isEmpty && window.locked.isEmpty) {
      _blockBulkWindows();
      return;
    }
    for (final entry in window.manifests.entries) {
      _manifestWindow[(
        sourceId: head.sourceId,
        seriesKey: head.seriesKey,
        chapterKey: entry.key,
      )] = entry.value;
    }
  }

  /// The cap the server named in a `batch_too_large` response, when it named
  /// one in the shape the reader/novel endpoints use (`details.max_chapters`)
  /// and it is still worth spending a bulk token on.
  int? _capFromBatchTooLarge(ApiError error, int floor) {
    final details = error.details;
    if (details is! Map) return null;
    final cap = details['max_chapters'];
    if (cap is num && cap >= floor) return cap.toInt();
    return null;
  }

  /// Leaves an early-access chapter alone until it opens: [lockedUntil] plus [kLockRetryGrace] (the device clock and the
  /// server's rarely agree to the second), or [kLockedUnknownRetry] when the source named no time. The reason line is the
  /// opening time on this phone's clock, or the server's own words when there is none. An instant that has already passed
  /// (the source is late, or this clock runs ahead) is no time to wait for: the chapter is asked for again after a wait that
  /// starts at [kLockedLateRetry] and doubles up to [kLockedUnknownRetry], under the server's own words.
  void _hold(ChapterIdentity id, DateTime? lockedUntil, String serverMessage) {
    final now = clock();
    var until = lockedUntil == null ? now.add(kLockedUnknownRetry) : lockedUntil.add(kLockRetryGrace);
    var reason = lockedUntil == null ? serverMessage : 'Opens at ${localOpenTime(lockedUntil)}';
    if (lockedUntil != null && !until.isAfter(now)) {
      final before = _lockBackoff[id];
      final wait = before == null || before.instant != lockedUntil
          ? kLockedLateRetry
          : (before.wait * 2 > kLockedUnknownRetry ? kLockedUnknownRetry : before.wait * 2);
      _lockBackoff[id] = (instant: lockedUntil, wait: wait);
      until = now.add(wait);
      reason = serverMessage;
    } else {
      _lockBackoff.remove(id);
    }
    _held[id] = (until: until, reason: reason);
    _publishHolds();
    _armHoldTimer();
  }

  /// Drops holds that have run out, and those of chapters no longer waiting in the queue (cancelled, deleted).
  void _pruneHolds(List<SavedChapter> pending) {
    final waiting = {for (final c in pending) c.identity};
    _lockBackoff.removeWhere((id, _) => !waiting.contains(id));
    if (_held.isEmpty) return;
    final now = clock();
    final before = _held.length;
    _held.removeWhere((id, h) => !h.until.isAfter(now) || !waiting.contains(id));
    if (_held.length != before) _publishHolds();
    _armHoldTimer();
  }

  void _publishHolds() {
    state = state.copyWith(heldReasons: {for (final e in _held.entries) e.key: e.value.reason});
  }

  /// One wake-up at the earliest hold's end, because a queue with nothing else to do idles and nothing would ask again.
  void _armHoldTimer() {
    _holdTimer?.cancel();
    _holdTimer = null;
    if (_held.isEmpty || _disposed) return;
    final next = _held.values.map((h) => h.until).reduce((a, b) => a.isBefore(b) ? a : b);
    final wait = next.difference(clock());
    _holdTimer = createTimer(wait.isNegative ? Duration.zero : wait, () {
      _holdTimer = null;
      if (!_disposed && _foreground && !_userPaused) unawaited(_kick());
    });
  }

  /// Rests the `bulk` bucket after a window came back useless.
  ///
  /// One cooldown for both window endpoints because the server charges them to
  /// ONE bucket — `core/rate_limit.py`'s `bulk_limit` covers
  /// `POST /reader/chapters/manifest` and `POST /novels/chapters` alike, sized
  /// far tighter than the single-chapter buckets because one call there is
  /// worth up to `max_chapters` upstream scrapes. A window that keeps failing
  /// must not turn into one bulk request per chapter.
  void _blockBulkWindows() {
    _bulkWindowBlockedUntil = DateTime.now().add(kBulkWindowCooldown);
    state = state.copyWith(pacedUntil: _bulkWindowBlockedUntil);
  }

  bool get _bulkWindowBlocked {
    final until = _bulkWindowBlockedUntil;
    return until != null && DateTime.now().isBefore(until);
  }

  /// Bounded retry at the chapter level: increments `retry_count` and, once
  /// [kMaxChapterManifestRetries] is reached, marks the chapter
  /// [DownloadChapterState.failed] with [error] — visible on the Downloads
  /// screen with a retry action, never silently dropped. Below the bound, a
  /// short backoff runs before returning so a broken chapter can't spin the
  /// loop tight; the row itself is left as-is (still `queued`/`downloading`)
  /// so the next pass picks it back up.
  Future<_ChapterOutcome> _recordChapterFailure(
    DownloadsStore store,
    SavedChapter chapter,
    String error,
  ) async {
    // Lost the connection: not this chapter's fault. Left queued; the next pass sees offline and idles.
    if (!(await _network()).online) return _ChapterOutcome.failed;
    await store.incrementRetry(chapter.rowId);
    final updated = await store.getChapter(chapter.identity);
    final retryCount = updated?.retryCount ?? kMaxChapterManifestRetries;
    if (retryCount >= kMaxChapterManifestRetries) {
      await store.markFailed(rowId: chapter.rowId, error: error);
      return _ChapterOutcome.failed;
    }
    await Future<void>.delayed(kChapterRetryBackoff);
    return _ChapterOutcome.failed;
  }

  /// Fetches every page in [pages] not already on disk, at most
  /// [kPageFetchConcurrency] at a time, re-checking a user pause and a cancel
  /// before each page, and the free-space floor and storage cap every few, so
  /// a single oversized chapter can genuinely stop mid-download. Returns a stop outcome when it had to bail
  /// early, or `null` to mean "kept going / finished" — the caller then checks
  /// page completeness.
  ///
  /// [kPageFetchConcurrency] is what this chapter *asks* for; the shared
  /// [DownloadRequestGate] is what it gets. Every sibling chapter runs this
  /// same loop, so the window stays a per-chapter shape while the gate
  /// keeps the sum of them at [kQueueRequestConcurrency].
  Future<_ChapterOutcome?> _fetchMissingPages(
    DownloadsStore store,
    int rowId, {
    required List<ManifestPage> pages,
    required bool reportsProgress,
  }) async {
    final already = await store.existingPageNumbers(rowId);
    final missing = pages.where((p) => !already.contains(p.number)).toList();
    // A resumed chapter starts partway along the bar rather than at zero.
    var done = pages.length - missing.length;
    _reportPageProgress(rowId, done: done, total: pages.length, lead: reportsProgress);

    // A rolling window: each lane takes the next page the moment its own lands. Fetching in fixed chunks made every
    // chunk wait for its slowest page, with the other lanes idle.
    final next = missing.iterator;
    var started = 0;
    _ChapterOutcome? stop;
    Future<void> lane() async {
      while (stop == null) {
        // The flags are free; the disk and cap checks are a platform call and a query, so once per window of pages.
        final reason = started++ % kPageFetchConcurrency == 0 ? await _pageStop(rowId) : _pageStopFlag(rowId);
        if (reason != null) stop ??= reason;
        if (stop != null || !next.moveNext()) return;
        final page = next.current;
        final savedBytes = await _fetchOnePageWithRetry(
          store,
          rowId,
          number: page.number,
          url: page.url,
        );
        // Only a page actually on disk moves the bar — a page that
        // exhausted its retries must not read as progress.
        if (savedBytes > 0) {
          done++;
          _reportPageProgress(
            rowId,
            done: done,
            total: pages.length,
            addBytes: savedBytes,
            lead: reportsProgress,
          );
        }
      }
    }

    await Future.wait([
      for (var i = 0; i < kPageFetchConcurrency && i < missing.length; i++) lane(),
    ]);
    // A rate-limit wait that a stop condition cut short left its pages missing: say why, rather than letting the
    // chapter count it as a failed try.
    if (stop == null && _rateLimitedUntil != null) return _pageStop(rowId);
    return stop;
  }

  /// The reason the pages of [rowId] must not be fetched right now, or null.
  Future<_ChapterOutcome?> _pageStop(int rowId) async {
    final flagged = _pageStopFlag(rowId);
    if (flagged != null) return flagged;
    if (await _isBelowFreeSpaceFloor()) return _ChapterOutcome.pausedFloor;
    if (await _isAtOrOverCap()) return _ChapterOutcome.pausedCap;
    return null;
  }

  /// The part of [_pageStop] that needs no I/O.
  _ChapterOutcome? _pageStopFlag(int rowId) {
    if (_cancelledRowIds.contains(rowId)) return _ChapterOutcome.cancelled;
    if (_userPaused) return _ChapterOutcome.pausedUser;
    if (_disposed) return _ChapterOutcome.pausedBackground;
    // Backgrounding pauses "before the next network call" (see setForeground): pages already on disk
    // stay, and the next pass after the app returns fetches the rest.
    if (!_foreground) return _ChapterOutcome.pausedBackground;
    return null;
  }

  /// How long the server asked for quiet, when [error] is a 429 from a page fetch (the dio client maps it to an [ApiError]
  /// carrying `Retry-After`); null for any other failure. Capped at [kRateLimitMaxWait], [kRateLimitDefaultWait] when it said nothing.
  Duration? _rateLimitWait(Object error) {
    final cause = error is DioException ? (error.error ?? error) : error;
    if (cause is! ApiError || cause.statusCode != 429) return null;
    final asked = cause.retryAfter ?? kRateLimitDefaultWait;
    return asked > kRateLimitMaxWait ? kRateLimitMaxWait : asked;
  }

  void _pauseForRateLimit(Duration wait) {
    final until = clock().add(wait);
    final current = _rateLimitedUntil;
    if (current != null && !until.isAfter(current)) return;
    _rateLimitedUntil = until;
    // The Downloads screen already words this as "the server is pacing downloads".
    state = state.copyWith(pacedUntil: until);
  }

  /// Sleeps out the server's rate-limit pause, looking up every [kRateLimitWaitSlice] so a cancel, a pause, the app leaving the
  /// foreground, or the disk filling up ends the wait at once. Returns false when it was cut short.
  Future<bool> _waitOutRateLimit(int rowId) async {
    var slices = 0;
    while (true) {
      final until = _rateLimitedUntil;
      if (until == null) return true;
      final left = until.difference(clock());
      if (left <= Duration.zero) {
        if (identical(_rateLimitedUntil, until)) _rateLimitedUntil = null;
        return true;
      }
      if (_cancelledRowIds.contains(rowId) || _userPaused || !_foreground || _disposed) return false;
      // The disk checks cost a platform call and a sum over the store, so every few slices rather than every one.
      if (slices++ % 4 == 3 && (await _isBelowFreeSpaceFloor() || await _isAtOrOverCap())) return false;
      await sleep(left < kRateLimitWaitSlice ? left : kRateLimitWaitSlice);
      if (_disposed) return false;
    }
  }

  /// Starts tracking [batch]; returns the initial `live` list for the state.
  List<ChapterLiveProgress> _startLive(List<SavedChapter> batch) {
    _liveByRow.clear();
    for (final c in batch) {
      _liveByRow[c.rowId] = ChapterLiveProgress(identity: c.identity, rowId: c.rowId, pageTotal: c.pageCount);
    }
    return _liveByRow.values.toList(growable: false);
  }

  void _emitLive() {
    try {
      state = state.copyWith(live: _liveByRow.values.toList(growable: false));
    } catch (_) {
      // Notifier disposed mid-run.
    }
  }

  /// A chapter's own future completed (any outcome): it leaves `live` at once.
  void _finishLive(int rowId) {
    if (_liveByRow.remove(rowId) != null) _emitLive();
  }

  void _startSpeedTimer() {
    _speedTimer?.cancel();
    final watch = Stopwatch()..start();
    var lastMs = 0;
    _speedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final nowMs = watch.elapsedMilliseconds;
      final secs = (nowMs - lastMs) / 1000.0;
      lastMs = nowMs;
      if (secs <= 0) return;
      for (final entry in _liveByRow.entries.toList()) {
        final c = entry.value;
        final inst = (c.bytesDone - c.sampledBytes) / secs;
        final smoothed = c.bytesPerSec == 0 ? inst : 0.5 * inst + 0.5 * c.bytesPerSec;
        _liveByRow[entry.key] = c.copyWith(bytesPerSec: smoothed < 1 ? 0.0 : smoothed, sampledBytes: c.bytesDone);
      }
      _emitLive();
    });
  }

  void _stopSpeedTimer() {
    _speedTimer?.cancel();
    _speedTimer = null;
  }

  /// Records [rowId]'s page counts and/or bytes. The lead also drives the legacy single-chapter
  /// fields immediately; everyone else is published on the next speed tick (or right away when
  /// the total first becomes known, so a bar never sits indeterminate for a second).
  void _reportPageProgress(
    int rowId, {
    required int done,
    required int total,
    int addBytes = 0,
    bool lead = false,
  }) {
    final c = _liveByRow[rowId];
    var emitNow = false;
    if (c != null) {
      emitNow = c.pageTotal != total;
      final first = c.bytesDone == 0 && addBytes == 0 && c.basePages == 0;
      _liveByRow[rowId] = c.copyWith(
        pagesDone: done,
        pageTotal: total,
        bytesDone: c.bytesDone + addBytes,
        basePages: first ? done : null,
      );
    }
    if (lead) {
      state = state.copyWith(
        pagesDone: done,
        pageTotal: total,
        live: c == null ? null : _liveByRow.values.toList(growable: false),
      );
    } else if (emitNow) {
      _emitLive();
    }
  }

  /// Returns the page's size in bytes once it is on disk, or 0 if it could not be saved.
  ///
  /// A 429 is the server saying "not yet", not a broken page: it waits what the server asked for (shared with every other
  /// page in flight, see [_rateLimitedUntil]) and the first one per page does not use up a try.
  Future<int> _fetchOnePageWithRetry(
    DownloadsStore store,
    int rowId, {
    required int number,
    required String url,
  }) async {
    var freeRateLimitRetry = true;
    for (var attempt = 1; attempt <= kMaxPageRetries; attempt++) {
      try {
        if (!await _waitOutRateLimit(rowId)) return 0;
        // Only the fetch is inside the gate. Holding a slot across the blob
        // write would let SQLite contention — the thing the write is already
        // serialised by — narrow the network ceiling as well.
        final bytes = await _gate.run(
          () => ref.read(chapterPageFetcherProvider).fetchPageBytes(url),
        );
        if (bytes.isEmpty) throw StateError('Empty page response');
        await store.savePage(rowId: rowId, pageNumber: number, bytes: bytes);
        return bytes.length;
      } catch (error) {
        final limited = _rateLimitWait(error);
        if (limited != null) {
          _pauseForRateLimit(limited);
          if (freeRateLimitRetry) {
            freeRateLimitRetry = false;
            attempt--;
            continue;
          }
          if (attempt >= kMaxPageRetries) return 0;
          continue; // the wait happens at the top of the next try
        }
        if (attempt >= kMaxPageRetries) return 0; // leaves the page missing;
        // markCompleteIfAllPagesPresent will correctly refuse to complete,
        // so the chapter is retried (not silently marked done) next pass.
        await Future<void>.delayed(kPageRetryBackoff);
      }
    }
    return 0;
  }
}

/// One chapter to enqueue — the shape `enqueueChapters` (from a "Download
/// series" action) takes, since the store itself has no way to learn a
/// connector's chapter list.
typedef ChapterQueueRequest = ({
  ChapterIdentity id,
  double? chapterNumber,
  String? title,
  String? seriesTitle,
  DownloadKind kind,
});

/// What to queue to keep [chapter]'s narration on the phone: its TEXT as
/// well as its audio.
///
/// Listening offline is the point of saving narration, and the reader opens a
/// chapter from its text — audio alone would be a file the phone cannot play
/// with the network off, and the follow-along highlight has nothing to light
/// up without the words. Both go through `ensureQueued`, so text already on
/// the phone is left exactly as it is. Text first, so the chapter is readable
/// before its megabytes of speech arrive.
List<ChapterQueueRequest> narrationDownloadRequests({
  required ChapterIdentity chapter,
  double? chapterNumber,
  String? title,
  String? seriesTitle,
}) {
  final text = textIdentity(chapter);
  return [
    (
      id: text,
      chapterNumber: chapterNumber,
      title: title,
      seriesTitle: seriesTitle,
      kind: DownloadKind.novel,
    ),
    (
      id: audioIdentity(text),
      chapterNumber: chapterNumber,
      title: title,
      seriesTitle: seriesTitle,
      kind: DownloadKind.audio,
    ),
  ];
}

final downloadQueueControllerProvider =
    NotifierProvider<DownloadQueueController, DownloadQueueState>(
  DownloadQueueController.new,
  name: 'downloadQueueController',
);
