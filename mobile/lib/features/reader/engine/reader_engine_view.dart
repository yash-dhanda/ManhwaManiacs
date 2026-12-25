import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent, PointerPanZoomUpdateEvent;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/core/logging/app_logger.dart';
import 'package:manhwamaniacs/core/network/api_image.dart';
import 'package:manhwamaniacs/core/platform/native_bridge.dart';
import 'package:manhwamaniacs/core/platform/system_ui.dart';
import 'package:manhwamaniacs/core/utils/haptics.dart';
import 'package:manhwamaniacs/features/downloads/models/chapter_identity.dart';
import 'package:manhwamaniacs/features/profiles/providers/profiles_providers.dart';
import 'package:manhwamaniacs/features/reader/engine/chapter_end_physics.dart';
import 'package:manhwamaniacs/features/reader/engine/cruise_engage.dart';
import 'package:manhwamaniacs/features/reader/engine/engine_live.dart';
import 'package:manhwamaniacs/features/reader/engine/lens_layout.dart';
import 'package:manhwamaniacs/features/reader/engine/menu_open.dart';
import 'package:manhwamaniacs/features/reader/engine/neighbour.dart';
import 'package:manhwamaniacs/features/reader/engine/page_crop.dart';
import 'package:manhwamaniacs/features/reader/engine/page_turn.dart';
import 'package:manhwamaniacs/features/reader/engine/panel_boxes.dart';
import 'package:manhwamaniacs/features/reader/engine/read_all_window.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_chrome_idle.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_engine.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_engine_options.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_engine_provider.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_engine_state.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_long_press.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_page_image.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_surface_slots.dart';
import 'package:manhwamaniacs/features/reader/engine/seam.dart';
import 'package:manhwamaniacs/features/reader/engine/tap_classifier.dart';
import 'package:manhwamaniacs/features/reader/engine/velocity.dart';
import 'package:manhwamaniacs/features/reader/engine/zoom_math.dart';
import 'package:manhwamaniacs/features/reader/models/bookmark.dart';
import 'package:manhwamaniacs/features/reader/models/reader_chapter.dart';
import 'package:manhwamaniacs/features/reader/models/reader_feed.dart';
import 'package:manhwamaniacs/features/reader/models/reader_page.dart';
import 'package:manhwamaniacs/features/reader/providers/private_reading_provider.dart';
import 'package:manhwamaniacs/features/reader/providers/reader_filter_provider.dart';
import 'package:manhwamaniacs/features/reader/providers/reader_profile_settings.dart';
import 'package:manhwamaniacs/features/reader/providers/reader_signals_provider.dart';
import 'package:manhwamaniacs/features/reader/providers/reader_ui_provider.dart';
import 'package:manhwamaniacs/features/reader/utils/auto_scroll_speed.dart';
import 'package:manhwamaniacs/features/reader/utils/page_extents.dart';
import 'package:manhwamaniacs/features/reader/utils/page_layout.dart';
import 'package:manhwamaniacs/features/reader/utils/reader_anchor.dart';
import 'package:manhwamaniacs/features/reader/utils/reader_display_mode.dart';
import 'package:manhwamaniacs/features/reader/utils/reader_image_cache.dart';
import 'package:manhwamaniacs/features/reader/utils/reader_scroll_controller.dart';
import 'package:manhwamaniacs/features/reader/utils/reader_tap_zones.dart';
import 'package:manhwamaniacs/features/reader/utils/reader_wakelock.dart';
import 'package:manhwamaniacs/features/reader/utils/scroll_storage.dart';
import 'package:manhwamaniacs/features/settings/models/reader_defaults.dart';
import 'package:manhwamaniacs/features/settings/providers/settings_provider.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _scrollSaveMs = 250;
const _progressSaveMs = 500;
const _autoNextChapterMs = 900;

/// Minimum milliseconds after a scroll event before a tap is treated as intentional.
const _postScrollCooldownMs = 300;

/// Max gap between two taps to register a double-tap.
const _doubleTapMs = 280;

/// Frames a deferred scroll-restore is allowed to home in for before it settles
/// wherever it has got to. See [_ReaderEngineViewState._attemptRestoreJump].
const _maxRestoreFrames = 30;

/// Longest frame delta auto-scroll will honour. Beyond this (a stall, GC pause
/// or the app returning from the background) we fall back to a single 60 fps
/// step so scrolling never lurches forward by a huge jump.
const _autoScrollMaxFrameSeconds = 0.1;

/// Pixels to advance auto-scroll for one frame lasting [dtSeconds], given a
/// target [speedPxPerSecond]. Frame-rate independent by design: driving this
/// off the real frame delta (rather than assuming 60 fps) keeps "Slow" the same
/// physical speed on 60, 90 and 120 Hz panels — the reader supports all three.
double autoScrollFrameDelta(double speedPxPerSecond, double dtSeconds) {
  if (dtSeconds <= 0 || dtSeconds > _autoScrollMaxFrameSeconds) {
    dtSeconds = 1 / 60;
  }
  return speedPxPerSecond * dtSeconds;
}

/// The skin-neutral reader: the page strip and every behaviour behind it,
/// with all chrome handed to [chromeBuilder].
///
/// Shared by both the local library reader and the online source reader. It
/// owns no data fetching and no persistence — callers pass the resolved
/// [ReaderFeed] plus optional callbacks for progress/bookmark saves and
/// chapter navigation. Every reader behaviour (fullscreen, scroll restore,
/// zoom, virtualized page list, cached images, edge prompts, auto-next) lives
/// here exactly once so the two entry points cannot drift.
///
/// It renders a FEED, not a chapter (spec R1). A feed of one is the ordinary
/// read and behaves exactly as it always did; a feed of several is one
/// continuous scroll across a chapter boundary, with the seam marked and
/// never blocking. Growing the feed is the caller's job — this widget only
/// says *when* ([onReachedFeedEnd] / [onReachedFeedStart]) — because only the
/// caller knows how to fetch a chapter and which one comes next.
///
/// It draws nothing over the pages itself: [chromeBuilder] is called with the
/// current [ReaderEngineState] whenever that changes, and [controller] carries
/// the commands a chrome can issue. Anything that would be a message on
/// screen is an [onEvent] instead.
class ReaderEngineView extends ConsumerStatefulWidget {
  const ReaderEngineView({
    super.key,
    required this.controller,
    required this.slots,
    required this.autoHideAfter,
    required this.chromeBuilder,
    this.onEvent,
    this.bookmarkAnchors = const {},
    required this.feed,
    required this.scrollStorageKey,
    required this.onBack,
    required this.onOpenSeries,
    this.initialPage = 1,
    this.initialAnchor,
    this.showBookmark = true,
    this.onSaveProgress,
    this.onAddBookmark,
    this.onPreviousChapter,
    this.onNextChapter,
    this.onReachedFeedEnd,
    this.onReachedFeedStart,
    this.pageExtents,
    this.options = const ReaderEngineOptions(),
    this.chapterMode = ReaderChapterMode.continuous,
    this.coverPalette,
    this.overscrollReturn = kOverscrollReturn,
    this.onReplaceChapter,
    this.loadNeighbour,
  });

  /// `continuous` (default, unchanged) or `single`: the strip holds one chapter, never appends a
  /// neighbour, and a pull past either end arms and commits the neighbour (glass 8.14.4).
  final ReaderChapterMode chapterMode;

  /// The series cover's palette: the page tint after six greyscale pages in a row.
  final List<Color>? coverPalette;

  /// The spring a chapter-end overscroll below 72 px returns on (`single` mode).
  final SpringDescription overscrollReturn;

  /// Called by `commitNeighbour` with the neighbour, after the overscroll is reset: the skin swaps
  /// the route for it (a replace under a constant page key) and the new feed arrives in this view.
  final void Function(ChapterIdentity chapter)? onReplaceChapter;

  /// Loads the neighbour chapter in a direction for `armNeighbour` (its manifest); null when there is none.
  final Future<ReaderChapter?> Function(NeighbourDirection direction)? loadNeighbour;

  /// Presentation and input parameters of the skin; the defaults are the legacy reader.
  final ReaderEngineOptions options;

  /// Publishes the state and receives the commands; owned by the caller.
  final ReaderEngine controller;

  /// Decorations drawn inside the strip.
  final ReaderSurfaceSlots slots;

  /// How long the chrome stays up before hiding itself.
  final Duration autoHideAfter;

  /// Everything drawn over the pages.
  final Widget Function(BuildContext context, ReaderEngineState state)
      chromeBuilder;

  /// Unlock, bookmark-saved and stale-anchor notices.
  final ValueChanged<ReaderEngineEvent>? onEvent;

  /// Bookmarks already stored, by chapter id; the engine adds the ones it
  /// saves this session. Only the reading chapter's reach the state.
  final Map<String, List<ReaderAnchor>> bookmarkAnchors;

  /// The chapters being read, as one page list. [ReaderFeed.single] is the
  /// ordinary case.
  final ReaderFeed feed;

  /// Opaque key used to persist/restore scroll position for the chapter this
  /// reader was OPENED at — the feed's anchor. Positions inside chapters the
  /// feed later grew into are carried by reading progress instead, which is
  /// per-chapter and already saved.
  final String scrollStorageKey;
  final int initialPage;

  /// Open at an EXACT position rather than at the top of [initialPage] — what
  /// tapping a bookmark hands over.
  ///
  /// Its page is chapter-local, like [initialPage], and the two agree by
  /// construction (the router derives one from the other). When it is set it
  /// also **beats the persisted scroll position**: a reader who deliberately
  /// tapped "62% of chapter 14" is asking to go there, and resuming them
  /// wherever they last stopped instead would silently ignore the tap.
  final ReaderAnchor? initialAnchor;

  final bool showBookmark;
  final VoidCallback onBack;

  /// Open the series page for this chapter, so the chapter list is reachable
  /// without retracing however the reader was entered. Required rather than
  /// optional: both entry points always know their series, and a null here
  /// would silently remove the only affordance for it.
  final VoidCallback onOpenSeries;

  /// Persist reading progress. Only the local library reader supplies this.
  ///
  /// Takes the chapter as well as the page because a continuous feed spans
  /// several: reading into chapter 12 has to record chapter 12, page N — the
  /// page number is chapter-local, never an index into the feed.
  final Future<void> Function(ReaderChapter chapter, int page)? onSaveProgress;

  /// Create a bookmark at the EXACT visible position of the chapter it
  /// belongs to. Only the local library reader. Return ``true`` when saved.
  ///
  /// The anchor's page is chapter-local (a continuous feed spans several
  /// chapters, and "page 3" means nothing without saying page 3 of what) and
  /// its fraction is of that page's own height.
  final Future<bool> Function(ReaderChapter chapter, ReaderAnchor anchor)?
      onAddBookmark;

  /// Navigate to the previous/next chapter as a fresh route. ``null`` disables
  /// that direction. In a continuous feed these are the edge prompts for a
  /// boundary the feed could not absorb (nothing beyond it, or the fetch
  /// failed) — crossing a loaded boundary never navigates.
  final VoidCallback? onPreviousChapter;
  final VoidCallback? onNextChapter;

  /// Called as the reader comes within [kSeamPrefetchPages] of either end of
  /// the feed, so the caller can fetch the adjacent chapter and hand back a
  /// longer feed **before** the seam is reached. Null in single-chapter mode,
  /// which is what keeps that mode exactly as it was.
  final Future<void> Function()? onReachedFeedEnd;
  final Future<void> Function()? onReachedFeedStart;

  /// Page geometry for this feed. The reader owns one per session when this
  /// is omitted; supplying it lets a test resolve a page's real size without a
  /// decoding image, which is otherwise unreachable from outside.
  final ReaderPageExtents? pageExtents;

  @override
  ConsumerState<ReaderEngineView> createState() => _ReaderEngineViewState();
}

class _ReaderEngineViewState extends ConsumerState<ReaderEngineView>
    with TickerProviderStateMixin, WidgetsBindingObserver
    implements ReaderEngineHost, ReaderGeometryHost, ReaderEngineExtrasHost {
  late final ReaderScrollController _scrollController;
  late final ReaderPageExtents _pageExtents;
  late final bool _ownsPageExtents;
  ReaderPageMetrics? _cachedMetrics;
  var _extentCommitScheduled = false;
  SharedPreferences? _prefs;
  ReaderWakelock? _wakelock;
  ReaderDisplayMode? _displayMode;
  NativeBridge? _nativeBridge;
  ReaderRefreshRate? _appliedRefreshRate;
  StreamSubscription<VolumeKeyDirection>? _volumeKeySubscription;
  Timer? _scrollSaveTimer;
  Timer? _progressSaveTimer;
  Timer? _autoNextTimer;
  late final ReaderChromeIdle _idle = ReaderChromeIdle(
    this,
    visible: () => ref.read(readerUiProvider).controlsVisible,
    hide: () => ref.read(readerUiProvider.notifier).setControlsVisible(false),
    after: () => widget.autoHideAfter,
    held: () => widget.options.chromeHeld?.call() ?? false,
    off: () => widget.options.chromeIdleOff?.call() ?? false,
  );

  // Scroll-driven state — published through the controller, never setState,
  // so a scroll rebuilds only the chrome and only when the state changed.
  ReaderFeedPosition _position = (
    flatIndex: 0,
    chapterIndex: 0,
    page: 1,
    pageCount: 1,
    chapterTitle: '',
  );
  var _atStart = false;
  var _atEnd = false;

  /// How far through its page the reading line is, 0–1.
  var _pageFraction = 0.0;

  /// Anchors saved through [bookmark] this session, by chapter id.
  final Map<String, List<ReaderAnchor>> _savedAnchors = {};

  /// The last chapter of the feed when the most recent
  /// [ReaderEngineView.onReachedFeedEnd] call started, and whether that call
  /// has completed — together they say whether it failed to add one.
  String? _extendFromLastId;
  var _extendCompleted = false;

  // Only bookmark pending still needs setState (affects Scaffold snackbar path)
  var _bookmarkPending = false;

  @override
  bool get bookmarkPending => _bookmarkPending;

  // Auto-scroll state
  bool _autoScrollActive = false;
  bool _disposing = false;
  Duration? _lastAutoScrollFrame;

  /// The last progress actually handed to [ReaderEngineView.onSaveProgress], and
  /// the one waiting on the debounce — both carry the chapter, because in a
  /// feed "page 3" means nothing without saying page 3 of what.
  (String chapterId, int page)? _lastSaved;
  (ReaderChapter chapter, int page)? _pending;

  /// The chapter the reading line was in at the last scroll callback — by id,
  /// because an index into the feed moves every time the window slides.
  String? _readingChapterId;

  /// Chapters whose completion has already been handed to
  /// [ReaderEngineView.onSaveProgress]. Kept apart from [_lastSaved] on purpose:
  /// that is only the most recent save, and a reader going back and forth
  /// over a seam would otherwise resend the same completion every time.
  final Set<String> _completedSent = {};
  var _initialScrollApplied = false;

  /// The chapter this reader was opened at. Scroll offsets are persisted
  /// relative to it and only while it is the one on screen; everything else
  /// resumes through per-chapter reading progress.
  late final String _anchorChapterId =
      widget.feed.chapters.isEmpty ? '' : widget.feed.chapters.first.id;

  /// One adjacent-chapter request in flight per direction. A failed request
  /// simply lets the next scroll event try again, which cannot spin: every
  /// attempt is a network round trip.
  var _loadingNext = false;
  var _loadingPrevious = false;

  // Deferred scroll-restore state. On a long webtoon the ListView.builder has
  // only laid out the viewport + cache extent on the first frame, so the true
  // maxScrollExtent is far smaller than a deep saved offset. We jump toward the
  // target across successive frames (each jump forces more pages to lay out and
  // grows maxScrollExtent) until we can land on it, and suppress scroll saves in
  // the meantime so a clamped-short interim offset never overwrites the saved one.
  double? _pendingRestoreOffset;
  double _lastRestoreMaxExtent = -1;
  var _restoreFrames = 0;

  /// The "this chapter changed" notice is shown at most once per reader
  /// session — a restore that homes in over several frames must not stack a
  /// SnackBar per frame.
  var _staleAnchorReported = false;
  var _autoNextTriggered = false;
  var _wakelockEnabled = false;
  Future<void>? _wakelockEnabling;
  var _lockInitialized = false;
  var _prefetchedThrough = 0;
  var _volumeKeyNavEnabled = false;

  // Skin options: taps, pinch, pan, auto-hide, completion.
  late TapClassifier _tapClassifier = _newClassifier();
  final DateTime _openedAt = DateTime.now();
  final ValueNotifier<double> _panX = ValueNotifier<double>(0);
  final ValueNotifier<bool> _pinching = ValueNotifier<bool>(false);
  final Map<int, Offset> _pointers = {};
  ({double distance, double zoom})? _pinchStart;
  Offset _pinchFocal = Offset.zero;
  ({Offset position, DateTime at})? _tapDown;
  AnimationController? _zoomController;
  double _downAccum = 0;
  DateTime _suppressAutoHideUntil = DateTime.fromMillisecondsSinceEpoch(0);
  final Set<String> _completedNotified = {};
  FurtherElsewhere? _furtherElsewhere;

  TapClassifier _newClassifier() => TapClassifier(
        doubleTapWindow: widget.options.doubleTapWindow,
        doubleTapSlop: widget.options.doubleTapSlop,
      );

  // Tap-detection state
  bool _isScrolling = false;

  /// The touch now down landed on a moving strip, or one that stopped inside the cooldown (the touch
  /// that catches a fling ends that scroll before [_noteTouchDown] runs). It is stopping the scroll,
  /// never a tap.
  bool _touchCaughtScroll = false;

  /// The strip is moving because of the reader's finger (a drag or the fling it started), not the app (auto-scroll,
  /// tap-to-scroll, a jump). Only that motion makes a touch a scroll stop and starts the cooldown.
  bool _userScroll = false;

  /// When the last scroll the reader's finger made ended.
  DateTime _lastScrollEnd = DateTime.fromMillisecondsSinceEpoch(0);

  /// The strip sat at its very bottom on the last scroll pass (the chapter end shows the menu once per arrival).
  bool _atBottom = false;
  Offset? _tapDownPosition;
  int _consecutiveCenterTaps = 0;
  DateTime _lastCenterTapTime = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastTapTime = DateTime.fromMillisecondsSinceEpoch(0);

  // Page borders (options.cropBorders). Pages are named by chapter id and page number, which survive a
  // feed that shifts and a chapter that turns from online to saved.
  final Map<(String, int), Rect> _crops = {};
  final Map<(String, int), Rect> _stagedCrops = {};
  final Set<(String, int)> _askedCrops = {};

  /// Pages on screen when the switch was turned on: they stay visible until their cut lands.
  final Set<(String, int)> _shownWhole = {};
  final Map<String, ({ChapterSideCrop cut, Set<int> waiting})> _chapterCrops = {};
  final Set<Timer> _cropTimers = {};

  double? _containerWidth;
  double? _containerHeight;

  /// Read in [build] and cached rather than looked up where it is used: the
  /// prefetch budget needs it on every scroll notification, and that is not a
  /// place to be walking the inherited-widget chain.
  double _devicePixelRatio = 1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _prefs ??= ref.read(sharedPrefsProvider);
    _wakelock ??= ref.read(readerWakelockProvider);
    _displayMode ??= ref.read(readerDisplayModeProvider);
    _nativeBridge ??= ref.read(nativeBridgeProvider);
  }

  @override
  void initState() {
    super.initState();
    widget.controller.attach(this);
    if (widget.options.lifecycleVolumeKeys) {
      WidgetsBinding.instance.addObserver(this);
    }
    _position = _positionAt(
      widget.feed.flatIndexOf(
            chapterId: _anchorChapterId,
            page: widget.initialPage,
          ) ??
          0,
    );
    _ownsPageExtents = widget.pageExtents == null;
    _pageExtents = widget.pageExtents ?? ReaderPageExtents(widget.feed.pages);
    _pageExtents.addListener(_handleExtentSubmission);
    _scrollController = ReaderScrollController()..addListener(_handleScroll);
    widget.controller.sampler.coverPalette = widget.coverPalette;
    widget.controller.ambient.panels.addListener(_publish);
    _publish();
    unawaited(tuneReaderImageCache(ref.read(nativeBridgeProvider)));
    unawaited(applyReadingSystemUiMode());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _restoreInitialScroll();
      final defaults = ref.read(readerDefaultsProvider);
      _syncWakelock(defaults.keepScreenAwake);
      _syncRefreshRate(defaults.refreshRate);
      _syncVolumeKeyNav(defaults.volumeKeyNavigation);
      // Apply lock mode from settings (once per session)
      if (!_lockInitialized && defaults.lockControls && widget.options.legacyWakeAndLock) {
        ref.read(readerUiProvider.notifier).setLocked(true);
        _lockInitialized = true;
      }
      // Start the auto-hide timer for the initial controls display
      _scheduleHideControls();
      // readerUiProvider is app-scoped, so autoScrollEnabled survives a
      // chapter transition (context.go rebuilds a fresh state). The build-time
      // listener only fires on a change, never on this initial mount, so
      // without this the toggle would read ON while scrolling had silently
      // stopped. Resume it here so the persisted state and behaviour agree.
      if (ref.read(readerUiProvider).autoScrollEnabled) {
        _startAutoScroll();
      }
    });
  }

  @override
  void didUpdateWidget(covariant ReaderEngineView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.detach(this);
      widget.controller.attach(this);
    }
    if (oldWidget.options.doubleTapWindow != widget.options.doubleTapWindow ||
        oldWidget.options.doubleTapSlop != widget.options.doubleTapSlop) {
      _tapClassifier = _newClassifier();
    }
    widget.controller.sampler.coverPalette = widget.coverPalette;
    if (!identical(oldWidget.feed, widget.feed)) {
      _dropStaleNeighbours(oldWidget.feed);
      _reconcileFeed(oldWidget.feed, widget.feed);
      _afterNeighbourSwap(oldWidget.feed);
    }
    if (oldWidget.options.cropBorders != widget.options.cropBorders) _switchCrop();
    _publish();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!widget.options.lifecycleVolumeKeys) return;
    unawaited(
      _syncVolumeKeyNav(
          state == AppLifecycleState.resumed && _defaults.volumeKeyNavigation,),
    );
  }

  /// Fold a grown or trimmed feed into the geometry **without moving what the
  /// reader is looking at**.
  ///
  /// Every shape the Read-all window produces — a chapter appended, one
  /// prepended, one released from either end, and the slides that are two of
  /// those in a single assignment — is the same fact stated differently: a run
  /// of chapters survived, some fell off each end, some appeared. So this
  /// finds that run once and derives the four counts from it, rather than
  /// matching a branch per shape.
  ///
  /// A branch per shape is only ever as complete as the shapes someone thought
  /// of, and the one nobody thought of was the backward slide: three chapters
  /// before and three after, released from the END. It matched nothing and
  /// fell through to the rebuild below, which corrects no offset — so a whole
  /// chapter appeared above the viewport and the reader went backwards by its
  /// height. That is the reported "after 2-3 chapters it sends me back".
  ///
  /// That [ReaderFeed] is immutable is what makes the run recoverable, and
  /// with it the correction: where the first surviving page sits now, minus
  /// where it sat before. Everything below that page keeps its extent, so
  /// pinning one page pins the whole feed.
  void _reconcileFeed(ReaderFeed before, ReaderFeed after) {
    // The geometry the reader is sitting in *right now*, read before the
    // extents are touched — only the outgoing geometry knows how tall the
    // departing pages were. Rebuilt from [before] when the cache happens to be
    // empty rather than correcting by zero: that is not a jump of nothing, it
    // is a jump nobody corrects.
    final old = _cachedMetrics ?? _metricsForFeed(before);
    _cachedMetrics = null;
    if (_askedCrops.isNotEmpty) {
      // A chapter that came back with another page count: its page numbers name other pictures now.
      for (final was in before.chapters) {
        if (!after.chapters.any((c) => c.id == was.id && c.pages.length != was.pages.length)) continue;
        _crops.removeWhere((key, _) => key.$1 == was.id);
        _stagedCrops.removeWhere((key, _) => key.$1 == was.id);
        _askedCrops.removeWhere((key) => key.$1 == was.id);
        _shownWhole.removeWhere((key) => key.$1 == was.id);
        _chapterCrops.remove(was.id);
      }
    }

    // Pinned on the chapter being read (or the nearest one that survived): a chapter re-resolved mid-window with another
    // page count splits the run, and pinning whichever piece came first re-estimated everything between it and the reader,
    // throwing them chapters back or forward.
    final run = _survivingRun(before, after, near: _position.chapterIndex);
    if (run == null) {
      // Nothing carried over — a caller replaced the feed wholesale. Start the
      // geometry over rather than guessing what moved.
      if (_ownsPageExtents) {
        _abandonPendingRestore();
        _pageExtents
          ..removeTrailingPages(before.length)
          ..appendPages(after.pages);
        _prefetchedThrough = 0;
      }
      return;
    }

    // Pages held by the chapters at [from] onwards. Spelled out rather than
    // left to [ReaderFeed.startOfChapter], whose clamp answers a run that
    // already ends at the last chapter with that chapter's start.
    int tailPages(ReaderFeed feed, int from) => from >= feed.chapters.length
        ? 0
        : feed.length - feed.startOfChapter(from);

    final droppedLeading = before.startOfChapter(run.oldStart);
    final droppedTrailing = tailPages(before, run.oldStart + run.length);
    final addedLeading = after.startOfChapter(run.newStart);
    final addedTrailing = tailPages(after, run.newStart + run.length);

    // Trailing first: dropping from the front would shift the indices the
    // trailing removal is expressed in.
    if (droppedTrailing > 0) _pageExtents.removeTrailingPages(droppedTrailing);
    if (droppedLeading > 0) _pageExtents.removeLeadingPages(droppedLeading);
    if (addedLeading > 0) {
      _pageExtents.prependPages(after.pages.sublist(0, addedLeading));
    }
    if (addedTrailing > 0) {
      _pageExtents
          .appendPages(after.pages.sublist(after.length - addedTrailing));
    }
    _prefetchedThrough = (_prefetchedThrough - droppedLeading + addedLeading)
        .clamp(0, after.length);
    // The chrome's idea of "which chapter" is an index into the feed, and
    // the feed's indices just moved. A slide scrolls nothing — that is the
    // whole point of the correction below — so nothing refreshes this until
    // the reader next moves, and a scrub in that gap resolved through the
    // OLD index into whatever chapter now sits at it: one chapter ahead.
    _position = _positionAt(
      _position.flatIndex - droppedLeading + addedLeading,
    );

    final metrics = _cachedMetrics = _buildMetrics();
    // The first surviving page's own top edge, then and now. Its seam divider
    // counts as part of that: a chapter that was mid-feed and is now the first
    // one loses the 96px it used to sit below, and so does everything under it.
    final delta = (metrics.offsetToPage(addedLeading + 1) +
            metrics.leadingInsetAt(addedLeading)) -
        (old.offsetToPage(droppedLeading + 1) +
            old.leadingInsetAt(droppedLeading));

    // A restore still homing in is chasing an absolute offset, and everything
    // it was aimed at just moved by [delta] — so move the target with it rather
    // than abandoning it. Opening Read-all mid-series asks for the chapter
    // behind the reader on the very first frames, and a downloaded one can
    // answer inside the restore's window; dropping the restore there is how
    // resuming lands at the top of the chapter instead of where they stopped.
    final pending = _pendingRestoreOffset;
    if (pending != null && delta != 0) {
      _pendingRestoreOffset = pending + delta;
      _lastRestoreMaxExtent = -1;
    }
    _scrollController.applyExtentCorrection(delta);
  }

  /// The longest run of chapters appearing, in order and unchanged, in both
  /// feeds — the pages whose measured extents survive the change, and the
  /// geometry the correction is measured against. Null when nothing survived.
  ///
  /// Chapter ids are unique within a feed ([ReaderFeed.of] drops duplicates),
  /// so the longest run is unambiguous. Page counts are compared as well as
  /// ids because a chapter reloaded at a different length shares no per-index
  /// geometry with the one it replaces: carrying its extents over would put
  /// every page below it at the wrong height, where treating it as dropped and
  /// re-added costs only a re-measure.
  static ({int oldStart, int newStart, int length})? _survivingRun(
    ReaderFeed before,
    ReaderFeed after, {
    int? near,
  }) {
    ({int oldStart, int newStart, int length})? best;
    var bestDistance = 1 << 30;
    // Chapters between [near] (an index into [before]) and the run: 0 when the run holds it.
    int distance(int start, int length) {
      if (near == null) return 0;
      if (near < start) return start - near;
      final end = start + length - 1;
      return near > end ? near - end : 0;
    }

    for (var o = 0; o < before.chapters.length; o++) {
      for (var n = 0; n < after.chapters.length; n++) {
        var length = 0;
        var pages = 0;
        while (o + length < before.chapters.length &&
            n + length < after.chapters.length) {
          final was = before.chapters[o + length];
          final now = after.chapters[n + length];
          if (was.id != now.id || was.pages.length != now.pages.length) break;
          pages += was.pages.length;
          length++;
        }
        // A run of nothing but empty chapters pins no page, so it can carry no
        // correction — that is no run at all.
        if (pages == 0) continue;
        final d = distance(o, length);
        if (d < bestDistance || (d == bestDistance && length > (best?.length ?? 0))) {
          best = (oldStart: o, newStart: n, length: length);
          bestDistance = d;
        }
      }
    }
    return best;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _zoomController?.dispose();
    _panX.dispose();
    _pinching.dispose();
    _disposing = true;
    widget.controller.ambient.panels.removeListener(_publish);
    _velocityIdle?.cancel();
    _wheelReset?.cancel();
    for (final t in _cropTimers) {
      t.cancel();
    }
    _lens.dispose();
    _stopAutoScroll();
    _flushProgress();
    _scrollSaveTimer?.cancel();
    _progressSaveTimer?.cancel();
    _autoNextTimer?.cancel();
    _autoNextTimer = null;
    _idle.dispose();
    unawaited(_releaseWakelock());
    unawaited(_displayMode?.reset());
    unawaited(_syncVolumeKeyNav(false));
    unawaited(_volumeKeySubscription?.cancel());
    if (_scrollController.hasClients &&
        _prefs != null &&
        _position.chapterIndex == _anchorIndex) {
      final relative = _storedOffset(_scrollController.offset);
      _saveScroll(relative < 0 ? 0 : relative);
    }
    _scrollController.dispose();
    _pageExtents.removeListener(_handleExtentSubmission);
    if (_ownsPageExtents) _pageExtents.dispose();
    widget.controller.detach(this);
    // Restore what the app launched with rather than hardcoding edgeToEdge:
    // on iOS that call was the only thing that ever un-hid the status bar, so
    // the app silently changed shape the first time a chapter was closed.
    unawaited(applyRestingSystemUiMode());
    super.dispose();
  }

  SharedPreferences _resolvedPrefs() => _prefs ?? ref.read(sharedPrefsProvider);

  /// Scroll-resume key namespaced by the active profile. This is a household /
  /// multi-profile app, so persisting under the bare chapter key leaked one
  /// persona's reading position into another's session (both readers shared a
  /// single SharedPreferences entry per chapter). Prefixing with the active
  /// profile id keeps each persona's position private.
  String get _scrollKey =>
      '${ref.read(activeProfileProvider)?.id ?? 'none'}:${widget.scrollStorageKey}';

  /// Where the anchor chapter sits in the feed, or -1 once a Read-all window
  /// has released it.
  int get _anchorIndex => widget.feed.indexOfChapter(_anchorChapterId);

  /// Scroll offset of the anchor chapter's first page. Offsets are persisted
  /// relative to this, so a chapter prepended above it — which shifts every
  /// absolute offset in the feed — does not silently invalidate a saved
  /// position.
  double get _anchorOrigin {
    final index = _anchorIndex;
    if (index <= 0) return readerListLeadingPadding;
    return _metrics.offsetToPage(widget.feed.startOfChapter(index) + 1);
  }

  /// The feed position for a flat page index — the one place the reader's
  /// coordinate (an index into the whole feed) is turned into the reader's
  /// meaning (a chapter and a page in it).
  ReaderFeedPosition _positionAt(int flatIndex) {
    final feed = widget.feed;
    if (feed.isEmpty) {
      return (
        flatIndex: 0,
        chapterIndex: 0,
        page: 1,
        pageCount: 1,
        chapterTitle: '',
      );
    }
    final index = flatIndex.clamp(0, feed.length - 1);
    final chapter = feed.chapterAt(index);
    return (
      flatIndex: index,
      chapterIndex: feed.chapterIndexAt(index),
      page: feed.pageWithinChapterAt(index),
      pageCount: chapter.pages.length,
      chapterTitle: chapter.title,
    );
  }

  /// Extra space reserved above the first page of every chapter after the
  /// first — the seam divider, as geometry rather than as a widget the list
  /// happens to contain. Empty for a single-chapter feed, which is what keeps
  /// that case pixel-identical to before.
  Map<int, double> get _seamInsets => _seamInsetsFor(widget.feed);

  /// Takes the feed rather than reading [widget.feed], so [_reconcileFeed] can
  /// still ask what the OUTGOING feed's dividers were — by the time it runs,
  /// [widget.feed] is already the new one.
  Map<int, double> _seamInsetsFor(ReaderFeed feed) {
    final options = widget.options;
    final top = options.topBandExtent > 0 &&
        widget.onPreviousChapter != null &&
        !feed.isEmpty;
    if (feed.isSingleChapter && !top) return const {};
    return {
      if (top) 0: options.topBandExtent,
      for (var c = 1; c < feed.chapters.length; c++)
        feed.startOfChapter(c): options.seamExtent,
    };
  }

  /// The width the strip column takes on a screen [screenWidth] wide: the screen, narrowed to
  /// the tablet column and the side margins, and never past the geometry's 768 px cap.
  double _columnWidth(double screenWidth) {
    final o = widget.options;
    var w = screenWidth;
    if (o.columnWidth != null) w = math.min(w, o.columnWidth!);
    w = w * (1 - 2 * o.sideMarginPct / 100);
    return o.columnWidth == null && o.sideMarginPct == 0
        ? screenWidth
        : math.min(w, _maxWidth);
  }

  /// The strip column's cap: 768 for the legacy path, 860 once a tablet column width is set.
  double get _maxWidth => widget.options.columnWidth != null ? kTabletStripMax : maxContentWidth;

  ReaderDefaults get _defaults => ref.read(readerDefaultsProvider);

  Haptics get _haptics => ref.read(hapticsProvider);

  Future<void> _syncWakelock(bool enabled) async {
    final wakelock = _wakelock;
    if (wakelock == null || !widget.options.legacyWakeAndLock) return;

    if (enabled && !_wakelockEnabled) {
      // Recorded before the platform round trip: a reader closed during it must still know to release.
      _wakelockEnabled = true;
      final enabling = _wakelockEnabling = wakelock.enable();
      try {
        await enabling;
      } catch (error, stackTrace) {
        // Called without an await from a post-frame callback: a throw would be an uncaught async error.
        _wakelockEnabled = false;
        appLogger.w('wakelock enable failed', error, stackTrace);
      }
      return;
    }

    if (!enabled && _wakelockEnabled) {
      await _releaseWakelock();
    }
  }

  /// Enable/disable hardware volume-key page turning. Subscribes to the
  /// native bridge's event stream only while enabled, and always disables
  /// native interception on dispose so leaving the reader restores normal
  /// volume behaviour everywhere else in the app.
  Future<void> _syncVolumeKeyNav(bool enabled) async {
    // The skin's reader turns pages with the volume keys on Android only (K08).
    if (enabled &&
        widget.options.lifecycleVolumeKeys &&
        (!mounted || Theme.of(context).platform != TargetPlatform.android)) {
      return;
    }
    if (enabled == _volumeKeyNavEnabled) return;
    _volumeKeyNavEnabled = enabled;

    final bridge = _nativeBridge;
    if (bridge == null) return;

    if (enabled) {
      _volumeKeySubscription ??=
          bridge.volumeKeyEvents.listen(_handleVolumeKey);
      await bridge.setVolumeKeyNavEnabled(true);
    } else {
      await bridge.setVolumeKeyNavEnabled(false);
      await _volumeKeySubscription?.cancel();
      _volumeKeySubscription = null;
    }
  }

  void _handleVolumeKey(VolumeKeyDirection direction) {
    if (!mounted) return;
    final forward = direction == VolumeKeyDirection.down;
    if (widget.options.lifecycleVolumeKeys) {
      // The skin's rule: one page, glided, page.turn.
      _haptics.selection();
      _jumpToPage(
          (_position.page + (forward ? 1 : -1))
              .clamp(1, math.max(1, _position.pageCount)),
          glide: true,);
      return;
    }
    _pageBy(forward: forward);
  }

  Future<void> _releaseWakelock() async {
    if (!_wakelockEnabled) return;
    _wakelockEnabled = false;
    // An enable still in flight lands first, so the disable is the last word and the screen can sleep again.
    try {
      await _wakelockEnabling;
    } catch (_) {}
    try {
      await _wakelock?.disable();
    } catch (error, stackTrace) {
      // Unawaited in dispose: nothing is left to handle it, and the screen sleeps on its own at worst.
      appLogger.w('wakelock disable failed', error, stackTrace);
    }
  }

  void _syncRefreshRate(ReaderRefreshRate rate) {
    if (_appliedRefreshRate == rate) return;
    _appliedRefreshRate = rate;
    unawaited(_displayMode?.apply(rate));
  }

  /// Page geometry for the current layout. Thrown away whenever a page's real
  /// size lands or the feed changes shape, so nothing ever reads a stale
  /// extent.
  ReaderPageMetrics get _metrics => _cachedMetrics ??= _buildMetrics();

  ReaderPageMetrics _buildMetrics() {
    final defaults = _defaults;
    return _metricsFor(
      direction: defaults.direction,
      fitMode: defaults.fitMode,
      viewportWidth:
          _columnWidth(_containerWidth ?? MediaQuery.sizeOf(context).width),
      viewportHeight: _containerHeight ?? MediaQuery.sizeOf(context).height,
      zoom: ref.read(readerUiProvider).zoomLevel,
    );
  }

  /// Geometry for [feed] against the extents exactly as they stand — reading
  /// no cache and writing none.
  ///
  /// Only [_reconcileFeed] wants this, and only when the cache is empty: the
  /// correction it computes is where a page sits now minus where it sat, and
  /// without the outgoing geometry there is no first half of that subtraction.
  ReaderPageMetrics _metricsForFeed(ReaderFeed feed) {
    final defaults = _defaults;
    return ReaderPageMetrics.of(
      _pageExtents,
      direction: defaults.direction,
      fitMode: defaults.fitMode,
      viewportWidth:
          _columnWidth(_containerWidth ?? MediaQuery.sizeOf(context).width),
      viewportHeight: _containerHeight ?? MediaQuery.sizeOf(context).height,
      zoom: ref.read(readerUiProvider).zoomLevel,
      leadingInsets: _seamInsetsFor(feed),
      maxWidth: _maxWidth,
      shownWidth: _shownWidthOf(feed),
    );
  }

  /// Reuse the cached geometry when nothing it is derived from has moved.
  ///
  /// [_cachedMetrics] is nulled by every mutation of [_pageExtents] and by
  /// [_reconcileFeed], so the arguments below are the only remaining inputs.
  /// Reusing the *instance* rather than rebuilding an equal one is what lets
  /// [_ReaderPageDelegate.shouldRebuild] recognise a rebuild that cannot have
  /// changed a single list child — a bookmark toggle, a filter change — and
  /// leave the ~20 live pages alone.
  ReaderPageMetrics _metricsFor({
    required ReadingDirection direction,
    required ReaderFitMode fitMode,
    required double viewportWidth,
    required double viewportHeight,
    required double zoom,
  }) {
    final cached = _cachedMetrics;
    if (cached != null &&
        cached.direction == direction &&
        cached.fitMode == fitMode &&
        cached.viewportWidth == viewportWidth &&
        cached.viewportHeight == viewportHeight &&
        cached.zoom == zoom &&
        cached.maxWidth == _maxWidth) {
      return cached;
    }
    return _cachedMetrics = ReaderPageMetrics.of(
      _pageExtents,
      direction: direction,
      fitMode: fitMode,
      viewportWidth: viewportWidth,
      viewportHeight: viewportHeight,
      zoom: zoom,
      leadingInsets: _seamInsets,
      maxWidth: _maxWidth,
      shownWidth: _shownWidthOf(widget.feed),
    );
  }

  void _saveScroll(double offset) {
    if (ref.read(privateReadingProvider)) {
      ref.read(privateReadingProvider.notifier).keepScroll(_scrollKey, offset);
    } else {
      unawaited(writeReaderScrollPositionByKey(_prefs!, _scrollKey, offset));
    }
  }

  void _restoreInitialScroll() {
    if (_initialScrollApplied || !_scrollController.hasClients) return;

    final prefs = _resolvedPrefs();
    final savedScroll = ref.read(privateReadingProvider.notifier).scrollOf(_scrollKey) ?? readReaderScrollPositionByKey(prefs, _scrollKey);
    final feed = widget.feed;
    final targetFlat = feed.flatIndexOf(
          chapterId: _anchorChapterId,
          page: widget.initialPage,
        ) ??
        0;
    final anchor = widget.initialAnchor;
    final initialOffset = anchor != null
        // An explicit anchor is a deliberate request for one position, so it
        // wins over the persisted scroll. `flatIndexOf` has already clamped
        // the page into the pages that still exist — landing on the nearest
        // valid one and saying so (see [_maybeReportStaleAnchor]) rather than
        // failing or dumping the reader at the top.
        ? offsetForAnchor(
            _metrics,
            (page: targetFlat + 1, fraction: anchor.fraction),
          )
        : resolveInitialScrollTop(
            // Stored relative to the anchor chapter; the feed is that one
            // chapter at open time, so this is the identity in the ordinary
            // case.
            savedScroll: savedScroll == null
                ? null
                : savedScroll + _anchorOrigin - readerListLeadingPadding,
            initialPage: widget.initialPage.clamp(1, feed.length),
            pageCount: feed.length,
            estimatedOffsetToPage: _metrics.offsetToPage(targetFlat + 1),
            // Where a saved offset can sit and still be reading the requested
            // page: its top up to a screen above (the reading line sits below
            // the viewport top), down to the next page's start.
            savedScrollWindow: (
              start: _metrics.offsetToPage(targetFlat + 1) - _scrollController.position.viewportDimension,
              end: targetFlat + 1 >= feed.length ? double.infinity : _metrics.offsetToPage(targetFlat + 2),
            ),
          );
    _maybeReportStaleAnchor();

    if (initialOffset <= 0) {
      _initialScrollApplied = true;
      _handleScroll();
      return;
    }

    // Defer the jump: the target offset may exceed the still-growing
    // maxScrollExtent on this first frame. _attemptRestoreJump nudges the list
    // forward frame by frame until it can land exactly on [initialOffset].
    _pendingRestoreOffset = initialOffset;
    _lastRestoreMaxExtent = -1;
    _restoreFrames = 0;
    _attemptRestoreJump();
  }

  /// Say — once, quietly — that the bookmark's page no longer exists and the
  /// reader has been put on the nearest one that does.
  ///
  /// A [ReaderStaleAnchor] event, which the legacy chrome shows as a SnackBar,
  /// and not an error: the chapter opened, the reader is reading,
  /// and the only thing worth telling them is why this is not quite the page
  /// they saved. Silence would be worse — a bookmark that lands somewhere
  /// else with no explanation reads as the app losing their place.
  void _maybeReportStaleAnchor() {
    final anchor = widget.initialAnchor;
    if (anchor == null || _staleAnchorReported) return;
    final feed = widget.feed;
    if (feed.isEmpty) return;
    final chapter = feed.chapters[feed.chapterIndexAt(0)];
    if (!anchorPageIsMissing(anchor.page, chapter.pages.length)) return;
    _staleAnchorReported = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !context.mounted) return;
      widget.onEvent?.call(
        ReaderStaleAnchor(
          openedPage: chapter.pages.length,
          requestedPage: anchor.page,
        ),
      );
    });
  }

  /// Give up on a restore that is still homing in.
  ///
  /// Marks the restore as applied so scroll saves resume; leaving
  /// [_pendingRestoreOffset] set would silently stop the reader ever persisting
  /// a position again for this chapter.
  void _abandonPendingRestore() {
    if (_pendingRestoreOffset == null) return;
    _pendingRestoreOffset = null;
    _initialScrollApplied = true;
  }

  /// Drive the deferred scroll-restore. Called once per frame while a restore is
  /// pending. Each interim jump extends the ListView.builder's laid-out range,
  /// so [maxScrollExtent] grows until it reaches the saved offset — at which
  /// point we land exactly on it. If the list stops growing before reaching the
  /// target (chapter genuinely shorter than the estimate), we settle at the real
  /// end. Only once landed do we mark [_initialScrollApplied] and let scroll
  /// saves resume, so a clamped-short interim offset can never be persisted.
  void _attemptRestoreJump() {
    final target = _pendingRestoreOffset;
    if (target == null) return;
    if (!mounted || !_scrollController.hasClients) {
      _abandonPendingRestore();
      return;
    }

    final maxExtent = _scrollController.position.maxScrollExtent;
    final reachedTarget = maxExtent >= target;
    final stoppedGrowing = maxExtent <= _lastRestoreMaxExtent;
    // The list reports the chapter's true extent from the first frame now, so a
    // restore lands on its first attempt. The budget is the backstop for a list
    // whose extent keeps creeping — without it a homing loop of jumpTo can run
    // for as long as pages keep resolving, and every frame of that loop drags
    // the reader back to where they left off while they are trying to read.
    final outOfFrames = ++_restoreFrames >= _maxRestoreFrames;

    if (reachedTarget || stoppedGrowing || outOfFrames) {
      _scrollController.jumpTo(target.clamp(0.0, maxExtent));
      _pendingRestoreOffset = null;
      _initialScrollApplied = true;
      _handleScroll();
      return;
    }

    // Still growing and not yet there: jump as far as we can now to force more
    // pages to lay out, then re-check next frame.
    _lastRestoreMaxExtent = maxExtent;
    _scrollController.jumpTo(target.clamp(0.0, maxExtent));
    WidgetsBinding.instance.addPostFrameCallback((_) => _attemptRestoreJump());
  }

  // ── Page extents ──────────────────────────────────────────────────────────

  /// A page has reported its real size. Fold it in when it is safe to touch the
  /// scroll position — never during build or layout, where a correction would
  /// assert.
  ///
  /// Always deferred to a post-frame callback, so however many pages decode
  /// between two frames they cost exactly one commit. Committing on the spot
  /// while the scheduler was idle — which is where a decode callback usually
  /// lands — meant one `setState`, one metrics rebuild and one full rebuild of
  /// every live list child *per page*, and pages decode in bursts.
  void _handleExtentSubmission() {
    if (!mounted || _extentCommitScheduled) return;
    if (_pageExtents.pendingRatios.isEmpty && _stagedCrops.isEmpty) return;
    _extentCommitScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _commitPageExtents());
    // addPostFrameCallback does not schedule a frame, so a size that lands
    // while nothing else is animating would otherwise never be committed.
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// Apply measured page sizes and undo the shove they give the pages below.
  ///
  /// Both halves land before the next layout, so the list is never laid out with
  /// the new extents and the old offset — that in-between state *is* the jump
  /// the reader sees. Corrections are computed against the pre-commit geometry
  /// for every pending page at once: a page growing above the viewport moves the
  /// pages after it and the viewport itself by the same amount, so their
  /// relative positions stay valid across the batch.
  void _commitPageExtents() {
    _extentCommitScheduled = false;
    if (!mounted || (_pageExtents.pendingRatios.isEmpty && _stagedCrops.isEmpty)) return;

    var correction = 0.0;
    setState(() => correction = _foldExtents());
    _scrollController.applyExtentCorrection(correction);

    // Deferred: maxScrollExtent still describes the old geometry until the
    // frame this setState schedules has laid out, and reading edge state off it
    // now could spuriously report the end of the chapter.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _handleScroll();
    });
  }

  /// Folds the staged sizes and border cuts into the geometry; returns the scroll correction owed.
  double _foldExtents() {
    final pending = Map<int, double>.of(_pageExtents.pendingRatios);
    final metrics = _metrics;
    final hasClients = _scrollController.hasClients;
    final scrollOffset = hasClients ? _scrollController.position.pixels : 0.0;

    var correction = 0.0;
    if (hasClients) {
      final changed = {
        ...pending.keys,
        if (_stagedCrops.isNotEmpty)
          for (var i = 0; i < widget.feed.length; i++)
            if (_stagedCrops.containsKey(_cropKey(widget.feed, i))) i,
      };
      for (final index in changed.toList()..sort()) {
        final ratio = pending[index] ?? _pageExtents.ratioAt(index);
        final crop = _stagedCrops.isEmpty ? null : _stagedCrops[_cropKey(widget.feed, index)];
        correction += scrollCorrectionForExtentChange(
          pageStart: metrics.offsetToPage(index + 1),
          oldExtent: metrics.extentAt(index),
          // Both sides have to span the same thing, and [pageStart] is the top
          // of the page's seam divider — which [extentAt] includes and
          // [extentForRatio] does not. Without the inset every seam page
          // resolving above the viewport under-corrected by the divider's 96px.
          newExtent: metrics.extentForRatio(ratio * (crop ?? _cropAt(widget.feed, index)).width) +
              metrics.leadingInsetAt(index),
          scrollOffset: scrollOffset,
        );
      }
    }

    _pageExtents.commitPending();
    _crops.addAll(_stagedCrops);
    _stagedCrops.clear();
    _cachedMetrics = null;
    return correction;
  }

  // ── Page borders ──────────────────────────────────────────────────────────

  static (String, int) _cropKey(ReaderFeed feed, int index) => (feed.chapterAt(index).id, feed.pageWithinChapterAt(index));

  /// Only a strip fitted to the width has side borders to give up.
  bool get _cropFits => _defaults.direction.isVertical && _defaults.fitMode == ReaderFitMode.width;
  bool get _cropOn => widget.options.cropBorders && _cropFits;

  Rect _cropAt(ReaderFeed feed, int index) => _crops.isEmpty || !_cropFits ? kFullPage : _crops[_cropKey(feed, index)] ?? kFullPage;

  double Function(int)? _shownWidthOf(ReaderFeed feed) => _crops.isEmpty ? null : (i) => _cropAt(feed, i).width;

  /// Looks for the borders of page [index], drawn with [shown], unless that was already asked.
  void _wantCrop(int index, ImageProvider shown) {
    final key = _cropKey(widget.feed, index);
    if (_crops.containsKey(key) || !_askedCrops.add(key)) return;
    final chapter = widget.feed.chapterAt(index);
    unawaited(pageBorderScans.scan(pageCropKey(widget.feed.pages[index]), shown).then((borders) {
      if (!mounted || !_askedCrops.contains(key)) return;
      if (borders == null) {
        _stagedCrops[key] = kFullPage;
        _handleExtentSubmission();
        return;
      }
      final known = _chapterCrops.putIfAbsent(chapter.id, () {
        final cut = ChapterSideCrop();
        // Pages scanned in an earlier visit count too, so the whole chapter agrees sooner.
        for (var i = 0; i < chapter.pages.length; i++) {
          final b = pageBorderScans[pageCropKey(chapter.pages[i])];
          if (b != null) cut.learn(i + 1, b);
        }
        return (cut: cut, waiting: <int>{});
      });
      known.cut.learn(key.$2, borders);
      known.waiting.add(key.$2);
      _releaseCrops(chapter);
    }),);
  }

  void _releaseCrops(ReaderChapter chapter) {
    final known = _chapterCrops[chapter.id];
    if (known == null) return;
    if (!known.cut.readyFor(chapter.pages.length)) {
      if (known.waiting.length > 1) return;
      late final Timer timer;
      timer = Timer(const Duration(milliseconds: 600), () {
        _cropTimers.remove(timer);
        known.cut.settled = true;
        _releaseCrops(chapter);
      });
      _cropTimers.add(timer);
      return;
    }
    for (final page in known.waiting) {
      _stagedCrops[(chapter.id, page)] = known.cut.rect;
    }
    known.waiting.clear();
    _handleExtentSubmission();
  }

  Widget _cropped(int index, Widget page) => _cropOn ? PageCropBox(crop: _cropAt(widget.feed, index), child: page) : page;

  /// The switch was used while reading: the reader stays on the same spot of the same page.
  void _switchCrop() {
    for (final t in _cropTimers) {
      t.cancel();
    }
    _cropTimers.clear();
    _askedCrops.clear();
    _chapterCrops.clear();
    _stagedCrops.clear();
    _shownWhole.clear();
    if (widget.options.cropBorders) {
      if (!_scrollController.hasClients || widget.feed.isEmpty) return;
      final m = _metrics;
      final top = _scrollController.offset;
      for (var i = 0; i < m.pageCount; i++) {
        final start = m.offsetToPage(i + 1);
        if (start < top + _scrollController.position.viewportDimension && start + m.extentAt(i) > top) {
          _shownWhole.add(_cropKey(widget.feed, i));
        }
      }
      return;
    }
    for (final key in _crops.keys) {
      _stagedCrops[key] = kFullPage;
    }
    final correction = _foldExtents();
    _crops.clear();
    _cachedMetrics = null;
    _scrollController.applyExtentCorrection(correction);
  }

  /// [scrollTop] from the top of the opening chapter, as if nothing was cut: the saved place means
  /// the same with the switch on or off.
  double _storedOffset(double scrollTop) {
    if (_crops.isEmpty) return scrollTop - _anchorOrigin + readerListLeadingPadding;
    final m = _metrics;
    final whole = ReaderPageMetrics(
      ratios: _pageExtents.layoutRatios,
      direction: m.direction,
      fitMode: m.fitMode,
      viewportWidth: m.viewportWidth,
      viewportHeight: m.viewportHeight,
      zoom: m.zoom,
      leadingInsets: m.leadingInsets,
      maxWidth: m.maxWidth,
    );
    return offsetForAnchor(whole, anchorAtOffset(m, scrollTop)) -
        whole.offsetToPage(widget.feed.startOfChapter(_anchorIndex) + 1) +
        readerListLeadingPadding;
  }

  void _handleScroll() {
    if (!_scrollController.hasClients) return;

    final defaults = _defaults;
    final position = _scrollController.position;
    final maxScroll = position.maxScrollExtent;
    final scrollOffset = position.pixels;
    final viewport = position.viewportDimension;
    final atStart = isAtReadingStart(
      scrollOffset: scrollOffset,
      viewport: viewport,
      maxScroll: maxScroll,
      direction: defaults.direction,
    );
    final atEnd = isAtReadingEnd(
      scrollOffset: scrollOffset,
      viewport: viewport,
      maxScroll: maxScroll,
      direction: defaults.direction,
    );

    // Derived from the same extents the list is laid out with, so the counter,
    // the scrubber and the pages can never drift apart.
    final flatPage = _readingPageAt(scrollOffset, maxScroll);
    final feedPosition = _positionAt(flatPage - 1);

    // Published through the controller — no setState, no page-list rebuild.
    _position = feedPosition;
    _atStart = atStart;
    _atEnd = atEnd;
    _pageFraction = _readingFraction(scrollOffset, feedPosition);

    _finishChaptersPassed(feedPosition);
    _notifyCompleted(feedPosition, scrollOffset, viewport);
    _scheduleProgressSave(feedPosition);
    _scheduleScrollSave(scrollOffset, feedPosition);
    _maybeAutoNextChapter(atEnd);
    _showMenuAtBottom(position);
    if (widget.chapterMode == ReaderChapterMode.continuous) {
      _maybeExtendFeed(feedPosition);
    } else {
      _maybePreloadNeighbour(flatPage);
    }
    _trackEngine();
    _prefetchUpcoming(flatPage);
    // Last, so the state carries what this pass started (a feed extension).
    _publish();
  }

  /// Fires [ReaderEngine.chapterCompleted] once per chapter per open, when the chapter's last
  /// page has scrolled up past 60 % of the viewport (cinematic 8.14.6): the page's end is above
  /// the line 60 % of the way down the screen. Looks at the reading chapter and the one above
  /// it, which is all a scroll callback can have crossed.
  void _notifyCompleted(
      ReaderFeedPosition position, double scrollOffset, double viewport,) {
    if (!_initialScrollApplied || widget.feed.isEmpty) return;
    final feed = widget.feed;
    final metrics = _metrics;
    for (final c in [position.chapterIndex, position.chapterIndex - 1]) {
      if (c < 0 || c >= feed.chapters.length) continue;
      final chapter = feed.chapters[c];
      if (chapter.pages.isEmpty || _completedNotified.contains(chapter.id)) {
        continue;
      }
      final lastFlat = feed.startOfChapter(c) + chapter.pages.length;
      final end =
          metrics.offsetToPage(lastFlat) + metrics.extentAt(lastFlat - 1);
      // The very end of the strip counts too: a chapter with no footer below it can never lift
      // its last page past the line, however far the reader scrolls.
      final atEnd = c == feed.chapters.length - 1 &&
          isAtScrollEnd(scrollOffset: scrollOffset, maxScroll: _scrollController.position.maxScrollExtent);
      if (end - scrollOffset <= viewport * 0.6 || atEnd) _emitCompleted(chapter);
    }
  }

  void _emitCompleted(ReaderChapter chapter) {
    if (!_completedNotified.add(chapter.id)) return;
    widget.controller.emitChapterCompleted((
      sourceId: chapter.sourceId ?? '',
      seriesKey: chapter.seriesId,
      chapterKey: chapter.id,
    ),);
  }

  /// The 1-based flat page being read with the top of the viewport at
  /// [scrollOffset].
  ///
  /// The reading line's answer everywhere but the true end of the list, where
  /// it is the last page. A last page shorter than the viewport less the
  /// trailing padding never gets its top up to the line before the scroll runs
  /// out — the credits banner under the newest chapter, a standard manga page
  /// on a tall phone — so at the very bottom the counter read one page short
  /// and the chapter could never be finished.
  ///
  /// Not while a restore is still homing in: its interim jumps land on the end
  /// of whatever has been laid out so far, which is not where the reader is.
  int _readingPageAt(double scrollOffset, double maxScroll) {
    final probed = _metrics.pageAtOffset(scrollOffset);
    if (!_initialScrollApplied || widget.feed.isEmpty) return probed;
    return isAtScrollEnd(scrollOffset: scrollOffset, maxScroll: maxScroll)
        ? widget.feed.length
        : probed;
  }

  /// Finish every chapter the reading line has just passed over going
  /// forwards.
  ///
  /// The debounced save never gets to report a chapter's last page once the
  /// line has moved on: crossing the seam inside the debounce re-arms it for
  /// the next chapter and the last-page save is dropped, so a chapter read
  /// straight through was left one page short of finished for good. The web
  /// hit the same thing and answers it the same way (`use-strip-progress.ts`).
  ///
  /// Every chapter between the two positions, not only the one directly above:
  /// one fling can clear a short chapter between two scroll callbacks.
  /// Crossing backwards finishes nothing — scrolling up to re-read is not
  /// reading on.
  void _finishChaptersPassed(ReaderFeedPosition position) {
    if (widget.onSaveProgress == null || widget.feed.isEmpty) return;
    // A restore homing in passes through positions nobody read: it can start
    // in a chapter prepended above the anchor and then land in the anchor,
    // which would read as crossing forwards out of a chapter never opened.
    if (!_initialScrollApplied) return;
    final chapters = widget.feed.chapters;
    final previous = _readingChapterId;
    _readingChapterId = chapters[position.chapterIndex].id;
    if (previous == null || previous == _readingChapterId) return;
    // Looked up in the feed as it stands now. A chapter the window has already
    // released answers -1 and is left alone.
    final from = widget.feed.indexOfChapter(previous);
    for (var i = from; i >= 0 && i < position.chapterIndex; i++) {
      final chapter = chapters[i];
      final lastPage = chapter.pages.length;
      if (lastPage == 0 || !_completedSent.add(chapter.id)) continue;
      // Straight through, not via the debounce — the debounce is what lost it.
      unawaited(_persistProgress(chapter, lastPage));
    }
  }

  /// Ask for the adjacent chapter while there is still reading left between
  /// here and the seam (spec R1: "prefetched before the seam is reached so it
  /// never stalls").
  ///
  /// Both directions, because a boundary you can only cross one way is a trap:
  /// scrolling back up into the chapter just finished has to work as well as
  /// scrolling down out of it.
  void _maybeExtendFeed(ReaderFeedPosition position) {
    final feed = widget.feed;
    final onEnd = widget.onReachedFeedEnd;
    if (onEnd != null &&
        !_loadingNext &&
        feed.length - position.flatIndex <= kSeamPrefetchPages) {
      _loadingNext = true;
      _extendFromLastId = feed.chapters.isEmpty ? null : feed.chapters.last.id;
      _extendCompleted = false;
      unawaited(
        onEnd().whenComplete(() {
          _loadingNext = false;
          _extendCompleted = true;
          if (mounted) _publish();
        }),
      );
    }

    final onStart = widget.onReachedFeedStart;
    if (onStart != null &&
        !_loadingPrevious &&
        position.flatIndex <= kSeamPrefetchPages) {
      _loadingPrevious = true;
      unawaited(onStart().whenComplete(() => _loadingPrevious = false));
    }
  }

  /// One at a time (no seams to extend into): at [kNeighbourPreloadAt] of the chapter the next chapter's manifest and first three
  /// pages load through [armNeighbour] (glass 8.14), so the next-chapter card and the commit land on warm data. Once per chapter.
  void _maybePreloadNeighbour(int flatPage) {
    final pages = widget.feed.pages.length;
    final chapter = widget.feed.chapters.lastOrNull?.id;
    if (pages == 0 || widget.loadNeighbour == null || chapter == null || _preloadedFor == chapter) return;
    if (flatPage / pages < kNeighbourPreloadAt) return;
    _preloadedFor = chapter;
    unawaited(armNeighbour(NeighbourDirection.next).then((_) {}, onError: (Object _) {}));
  }

  /// Warm the next few pages' decoded bitmaps ahead of the visible page so fast
  /// scrolling stays smooth. Uses the same [ResizeImage] key as the rendered
  /// page, so a prefetched page is a cache hit (no re-decode) when it scrolls
  /// into view. Monotonic — never re-warms pages already requested.
  ///
  /// How *many* pages is decided in bytes rather than pages — see
  /// [readerPrefetchTarget]. The page sizes that budget needs are the ones the
  /// extents machinery is already learning from every decode, so a heavy
  /// source narrows the window on its own within a frame or two of the chapter
  /// opening, and a cheap one widens past the eight pages this used to warm
  /// unconditionally.
  ///
  /// Warms from disk for a downloaded page. Before that branch existed a
  /// downloaded chapter — the one that should be the smoothest — got no
  /// warm-up at all: its pages carry an empty [ReaderPage.imageUrl], so every
  /// advance fired eight fetches for the empty string, swallowed the errors and
  /// moved the high-water mark past them anyway.
  void _prefetchUpcoming(int visiblePage) {
    if (!mounted) return;
    final pages = widget.feed.pages;
    if (pages.isEmpty) return;

    final decodeWidth = readerDecodeWidth(_containerWidth, _devicePixelRatio);
    // [visiblePage] is 1-based; the budget is spent from the page on screen
    // outwards, because that page's bitmap is resident too.
    final target = readerPrefetchTarget(
      fromIndex: visiblePage - 1,
      pageCount: pages.length,
      knownPageBytes: (index) => readerDecodedPageBytes(
        decodeWidth: decodeWidth,
        pixelWidth: _pageExtents.pixelWidthAt(index),
        ratio: _pageExtents.resolvedRatioAt(index),
      ),
    );
    if (target <= _prefetchedThrough) return;

    final headers = apiImageHttpHeaders(
      ref.read(authTokenStoreProvider).token,
      profileId: ref.read(activeProfileProvider)?.id,
    );
    var reached = _prefetchedThrough;
    // Never warm behind the reader. The high-water mark alone cannot be trusted
    // to say that: a feed replaced wholesale resets it to zero while the reader
    // is deep in the list, and the walk would then fire a precache for every
    // page from the top — two chapters they have already read, decoded in one
    // burst on the busiest frame there is.
    var from = _prefetchedThrough;
    if (visiblePage - 1 > from) from = visiblePage - 1;
    for (var i = from; i < target; i++) {
      final page = pages[i];
      final localFile = page.localFile;
      if (localFile == null && page.imageUrl.isEmpty) {
        // Nothing to warm from. Leave the high-water mark here rather than
        // stepping over it, so the page is tried again once the feed hands it
        // a source.
        break;
      }
      final provider = ResizeImage.resizeIfNeeded(
        decodeWidth,
        null,
        localFile != null
            ? FileImage(localFile) as ImageProvider
            : CachedNetworkImageProvider(page.imageUrl, headers: headers),
      );
      // Fire and forget; swallow errors so a bad page never crashes reading.
      precacheImage(provider, context, onError: (_, __) {});
      if (_cropOn) _wantCrop(i, provider);
      reached = i + 1;
    }
    _prefetchedThrough = reached;
  }

  void _scheduleScrollSave(double scrollTop, ReaderFeedPosition position) {
    // While a deferred restore is still homing in on the saved offset, the
    // controller sits at a clamped-short interim position. Persisting it would
    // overwrite the very offset we are trying to restore, so hold off until the
    // restore has landed.
    if (_pendingRestoreOffset != null) return;
    // The saved offset belongs to the chapter this reader was opened at. Once
    // the reader has scrolled on into a later chapter, that chapter's own
    // reading progress is the resume point and an offset measured across a
    // seam would mean nothing on a feed rebuilt from one chapter.
    if (position.chapterIndex != _anchorIndex) return;
    final relative = _storedOffset(scrollTop);
    _scrollSaveTimer?.cancel();
    _scrollSaveTimer = Timer(const Duration(milliseconds: _scrollSaveMs), () {
      if (_prefs == null) return;
      _saveScroll(relative < 0 ? 0 : relative);
    });
  }

  void _scheduleProgressSave(ReaderFeedPosition position) {
    if (widget.onSaveProgress == null || widget.feed.isEmpty) return;
    final chapter = widget.feed.chapters[position.chapterIndex];
    final next = (chapter, position.page);
    // The debounce only has to restart when there is something new to save.
    // This runs on every scroll callback — at least once a frame during a
    // fling — and re-arming it there was cancelling and allocating a Timer per
    // frame to schedule the write it had just scheduled.
    if (_pending == next && (_progressSaveTimer?.isActive ?? false)) return;
    _pending = next;
    _progressSaveTimer?.cancel();
    _progressSaveTimer =
        Timer(const Duration(milliseconds: _progressSaveMs), () {
      _persistProgress(chapter, position.page);
    });
  }

  void _flushProgress() {
    if (widget.onSaveProgress == null) return;
    _progressSaveTimer?.cancel();
    final pending = _pending;
    if (pending == null) return;
    if (_lastSaved == (pending.$1.id, pending.$2)) return;
    _persistProgress(pending.$1, pending.$2);
  }

  /// Saves [page] against [chapter], not against the feed.
  ///
  /// The de-duplication key is the pair: reading forwards out of chapter 5
  /// page 20 into chapter 6 page 1 must save both, and a page-number-only
  /// guard would have swallowed the second time the reader crossed a seam
  /// onto a page number it had already been on.
  Future<void> _persistProgress(ReaderChapter chapter, int page) async {
    final save = widget.onSaveProgress;
    if (save == null) return;
    if (page <= 0 || _lastSaved == (chapter.id, page)) return;
    _lastSaved = (chapter.id, page);
    await save(chapter, page);
  }

  void _maybeAutoNextChapter(bool atEnd) {
    // In a continuous feed the seam IS the mechanism: reaching the end of a
    // chapter scrolls into the next one, and navigating on top of that would
    // be the transition the feed exists to remove. Reaching the end of the
    // FEED with nothing left to load leaves the edge prompt, which is the
    // honest affordance for a boundary that could not be absorbed.
    if (widget.onReachedFeedEnd != null) {
      _autoNextTimer?.cancel();
      _autoNextTimer = null;
      return;
    }
    // One at a time (a Glass input) owns its end of chapter: the skin's pull, card and Auto next rule replace this timer.
    if (_single ||
        !_defaults.autoNextChapter ||
        !atEnd ||
        widget.onNextChapter == null ||
        _autoNextTriggered) {
      _autoNextTimer?.cancel();
      _autoNextTimer = null;
      return;
    }

    if (_autoNextTimer != null) return;

    _autoNextTimer =
        Timer(const Duration(milliseconds: _autoNextChapterMs), () {
      if (!mounted || _autoNextTriggered) return;
      _autoNextTriggered = true;
      _haptics.selection();
      widget.onNextChapter?.call();
    });
  }


  // ── Glass engine duties (glass 15.4) ───────────────────────────────────────

  final VelocityTracker100 _velocity = VelocityTracker100();
  Timer? _velocityIdle;
  final Map<String, SeamWatcher> _seamWatchers = {};
  final WheelAccumulator _wheel = WheelAccumulator();
  Timer? _wheelReset;
  NeighbourPhase _neighbourPhase = NeighbourPhase.idle;
  final Map<NeighbourDirection, Future<NeighbourInfo>> _armed = {};
  final Map<NeighbourDirection, ReaderChapter> _armedChapter = {};

  /// The chapter whose next neighbour [_maybePreloadNeighbour] already asked for.
  String? _preloadedFor;
  double _pendingFling = 0;
  NeighbourDirection? _pendingDir;
  String? _pendingChapterId;
  bool _cruiseWatch = false;
  bool _dragging = false;
  double? _autoPx;
  String? _samplerKey;
  ImageProvider? _samplerProvider;
  final ValueNotifier<({LensTransform t, LensClip clip})?> _lens = ValueNotifier(null);

  bool get _single => widget.chapterMode == ReaderChapterMode.single;

  void _patchState({double? velocity, double? seam, bool clearSeam = false, double? overscroll}) {
    final c = widget.controller;
    final next = c.value.copyWith(
        scrollVelocity: velocity, seamProgress: seam, clearSeamProgress: clearSeam, overscrollExtent: overscroll,);
    if (next != c.value) c.value = next;
  }

  void _setVelocity(double v) {
    final c = widget.controller;
    c.live.scrollVelocity.value = v;
    c.sampler.setVelocity(v);
    final sv = stateVelocity(c.value.scrollVelocity, v);
    if (sv != c.value.scrollVelocity) _patchState(velocity: sv);
  }

  /// Runs on every scroll callback: velocity, seams, the chapter-end pull, the page sample, cruise.
  void _trackEngine() {
    if (!_scrollController.hasClients || widget.feed.isEmpty) return;
    final pos = _scrollController.position;
    _velocity.add(SchedulerBinding.instance.currentSystemFrameTimeStamp, pos.pixels);
    final v = _velocity.velocity();
    _setVelocity(v);
    _velocityIdle?.cancel();
    _velocityIdle = Timer(const Duration(milliseconds: 120), () {
      _velocity.reset();
      if (mounted) _setVelocity(0);
    });
    _trackSeams(pos);
    if (_single && _wheelReset == null) {
      final over = pos.pixels > pos.maxScrollExtent
          ? pos.pixels - pos.maxScrollExtent
          : pos.pixels < pos.minScrollExtent
              ? pos.pixels - pos.minScrollExtent
              : 0.0;
      _setOverscroll(over, NeighbourVia.touch);
    }
    _feedSampler(pos, v);
    _checkCruise(pos, v);
  }

  void _trackSeams(ScrollPosition pos) {
    final feed = widget.feed;
    final c = widget.controller;
    double? progress;
    if (_defaults.direction == ReadingDirection.vertical) {
      final m = _metrics;
      final vp = pos.viewportDimension;
      for (var i = 1; i < feed.chapters.length; i++) {
        final flat = feed.startOfChapter(i);
        final h = m.leadingInsetAt(flat);
        if (h <= 0) continue;
        final top = m.offsetToPage(flat + 1) - pos.pixels;
        progress ??= seamProgress(top, h, vp);
        for (final e in (_seamWatchers[feed.chapters[i].id] ??= SeamWatcher())
            .update(feed.chapters[i].id, top, h, vp * 0.38)) {
          c.emitSeam(e);
        }
      }
    }
    c.live.seamProgress.value = progress;
    final ss = stateSeam(c.value.seamProgress, progress);
    if (ss != c.value.seamProgress) _patchState(seam: ss, clearSeam: ss == null);
  }

  void _setOverscroll(double over, NeighbourVia via) {
    final c = widget.controller;
    c.live.overscrollExtent.value = over;
    final so = stateOverscroll(c.value.overscrollExtent, over);
    if (so != c.value.overscrollExtent) _patchState(overscroll: so);
    final phase = neighbourPhase(over);
    if (phase != _neighbourPhase) {
      _neighbourPhase = phase;
      c.emitNeighbour(NeighbourEvent(
          phase, over >= 0 ? NeighbourDirection.next : NeighbourDirection.previous, via,),);
    }
  }

  ImageProvider _providerFor(ReaderPage page) {
    final file = page.localFile;
    if (file != null) return FileImage(file);
    return CachedNetworkImageProvider(
      page.imageUrl,
      headers: apiImageHttpHeaders(ref.read(authTokenStoreProvider).token, profileId: ref.read(activeProfileProvider)?.id),
    );
  }

  void _feedSampler(ScrollPosition pos, double v) {
    final feed = widget.feed;
    final flat = _metrics.pageAtOffset(pos.pixels + pos.viewportDimension * 0.38) - 1;
    if (flat < 0 || flat >= feed.length) return;
    final page = feed.pages[flat];
    final key = page.localFile?.path ?? page.imageUrl;
    if (key.isEmpty) return;
    if (key != _samplerKey) {
      _samplerKey = key;
      _samplerProvider = _providerFor(page);
    }
    widget.controller.sampler.onScroll(key, _samplerProvider!, page.tint, v);
  }

  void _checkCruise(ScrollPosition pos, double v) {
    if (!_cruiseWatch) return;
    final coasting = pos.isScrollingNotifier.value && !_dragging;
    if (!coasting) return;
    final x = engageSpeed(v);
    if (x == null) return;
    _cruiseWatch = false;
    final px = x * 60;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.position.jumpTo(_scrollController.position.pixels);
      startAutoScroll(px, Duration.zero);
      widget.controller.emitCruiseEngaged(CruiseEngaged(x, px));
    });
  }

  Widget _wheelListener(Widget child) => !_single
      ? child
      : Listener(
          behavior: HitTestBehavior.translucent,
          onPointerSignal: (e) {
            if (e is PointerScrollEvent) _onWheel(e.scrollDelta.dy);
          },
          onPointerPanZoomUpdate: (PointerPanZoomUpdateEvent e) => _onWheel(-e.panDelta.dy),
          child: child,
        );

  /// A wheel or trackpad scroll by [dy] (positive = forward) at a chapter edge drives the pull on
  /// the 140 / 210 px wheel mapping (mice and trackpads), with a 400 ms reset.
  void _onWheel(double dy) {
    if (!_scrollController.hasClients || dy == 0) return;
    final pos = _scrollController.position;
    final atEnd = pos.pixels >= pos.maxScrollExtent - 0.5 && dy > 0;
    final atStart = pos.pixels <= pos.minScrollExtent + 0.5 && dy < 0;
    if (!atEnd && !atStart) return;
    final sign = atEnd ? 1.0 : -1.0;
    final acc = _wheel.add(dy.abs(), Duration.zero);
    _setOverscroll(sign * wheelDisplayed(acc), NeighbourVia.wheel);
    _wheelReset?.cancel();
    _wheelReset = Timer(const Duration(milliseconds: 400), () {
      _wheelReset = null;
      _wheel.reset();
      if (mounted && _neighbourPhase != NeighbourPhase.locked) _setOverscroll(0, NeighbourVia.wheel);
    });
  }

  /// Bumped whenever the armed neighbours are thrown away, so a load still in flight cannot put its chapter back.
  int _armEpoch = 0;

  /// A neighbour is the chapter beside the feed's edge when it was armed. Reaching another chapter without the pull
  /// (the chrome's Next, the chapter list, a key) leaves the old one cached, and the next pull would replace the route
  /// with the chapter already open. A pending commit is the pull itself landing: [commitNeighbour] already cleared the
  /// cache and [_afterNeighbourSwap] needs its pending state untouched.
  void _dropStaleNeighbours(ReaderFeed before) {
    if (_pendingChapterId != null) return;
    if (before.chapters.firstOrNull?.id == widget.feed.chapters.firstOrNull?.id &&
        before.chapters.lastOrNull?.id == widget.feed.chapters.lastOrNull?.id) {
      return;
    }
    _armEpoch++;
    _armed.clear();
    _armedChapter.clear();
  }

  @override
  Future<NeighbourInfo> armNeighbour(NeighbourDirection direction) => _armed[direction] ??= _loadNeighbour(direction);

  Future<NeighbourInfo> _loadNeighbour(NeighbourDirection direction) async {
    final epoch = _armEpoch;
    try {
      final load = widget.loadNeighbour;
      if (load == null) throw StateError('no loadNeighbour');
      final ch = await load(direction);
      if (ch == null || ch.pages.isEmpty) throw StateError('no ${direction.name} chapter');
      if (epoch == _armEpoch) _armedChapter[direction] = ch;
      final first = ch.pages.first;
      if (mounted) {
        // The first three pages: the card waits on the first; the next two warm behind it.
        for (final p in ch.pages.skip(1).take(2)) {
          unawaited(precacheImage(_providerFor(p), context, onError: (_, __) {}));
        }
        try {
          await precacheImage(_providerFor(first), context, onError: (_, __) {}).timeout(const Duration(seconds: 2));
        } catch (_) {}
      }
      return NeighbourInfo(
        chapter: (sourceId: ch.sourceId ?? '', seriesKey: ch.seriesId, chapterKey: ch.id),
        pageCount: ch.pages.length,
        firstPageUrl: first.imageUrl,
        minutes: neighbourMinutes(ch.pages.length),
      );
    } catch (_) {
      if (epoch == _armEpoch) unawaited(_armed.remove(direction));
      rethrow;
    }
  }

  @override
  void commitNeighbour(NeighbourDirection direction, double velocity) {
    final ch = _armedChapter[direction];
    final cb = widget.onReplaceChapter;
    if (ch == null || cb == null) return;
    _pendingFling = velocity;
    _pendingDir = direction;
    _pendingChapterId = ch.id;
    _armed.clear();
    _armedChapter.clear();
    _wheelReset?.cancel();
    _wheelReset = null;
    _wheel.reset();
    if (_scrollController.hasClients) {
      final p = _scrollController.position;
      if (p.outOfRange) p.jumpTo(p.pixels.clamp(p.minScrollExtent, p.maxScrollExtent));
    }
    _setOverscroll(0, NeighbourVia.touch);
    cb((sourceId: ch.sourceId ?? '', seriesKey: ch.seriesId, chapterKey: ch.id));
  }

  /// The new chapter arrived: start it at its top (next) or bottom (previous) and carry the momentum.
  ///
  /// Only once the feed holds the committed chapter: any other feed change (a Read-all slide, a re-resolved chapter) arriving
  /// first used to take the pending swap and throw the reader to the top or the bottom of the whole feed.
  void _afterNeighbourSwap(ReaderFeed before) {
    final dir = _pendingDir;
    final id = _pendingChapterId;
    if (dir == null || id == null || !widget.feed.contains(id) || before.contains(id)) return;
    final v = _pendingFling;
    _pendingDir = null;
    _pendingChapterId = null;
    _pendingFling = 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final i = widget.feed.indexOfChapter(id);
      if (i < 0) return;
      final p = _scrollController.position;
      final start = widget.feed.startOfChapter(i);
      final end = start + widget.feed.chapters[i].pages.length;
      final target = dir == NeighbourDirection.next
          ? (i == 0 ? p.minScrollExtent : _metrics.offsetToPage(start + 1))
          : (end >= widget.feed.length ? p.maxScrollExtent : _metrics.offsetToPage(end + 1) - p.viewportDimension);
      p.jumpTo(target.clamp(p.minScrollExtent, p.maxScrollExtent));
      if (v != 0) continueFling(v);
    });
  }

  @override
  void continueFling(double velocity) {
    if (velocity == 0 || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final sim = _ClampedFriction(pos.pixels, velocity, pos.minScrollExtent, pos.maxScrollExtent);
    if (pos is ScrollPositionWithSingleContext) {
      // ignore: invalid_use_of_protected_member
      pos.beginActivity(BallisticScrollActivity(pos, sim, this, false));
    }
  }

  @override
  void engageFromVelocity() => _cruiseWatch = true;

  @override
  void startAutoScroll(double pxPerSecond, Duration ramp) {
    if (pxPerSecond <= 0) return;
    _autoPx = pxPerSecond;
    widget.controller.autoScroll.configure(ramp: ramp);
    if (!ref.read(readerUiProvider).autoScrollEnabled) {
      ref.read(readerUiProvider.notifier).toggleAutoScroll();
    }
  }

  @override
  void setAutoScrollPxPerSecond(double pxPerSecond) {
    if (pxPerSecond > 0) _autoPx = pxPerSecond;
  }

  @override
  void pageLayerTransform(LensTransform? t, LensClip? clip) {
    _lens.value = (t == null || clip == null) ? null : (t: t, clip: clip);
  }

  Widget _buildLens() => ValueListenableBuilder<({LensTransform t, LensClip clip})?>(
        valueListenable: _lens,
        builder: (context, lens, _) => lens == null
            ? const SizedBox.shrink()
            : AnimatedBuilder(animation: _scrollController, builder: (context, _) => _lensLayer(context, lens.t, lens.clip)),
      );

  Widget _lensLayer(BuildContext context, LensTransform t, LensClip clip) {
    if (!_scrollController.hasClients || widget.feed.isEmpty) return const SizedBox.shrink();
    final feed = widget.feed;
    final m = _metrics;
    final px = _scrollController.position.pixels;
    final first = math.max(0, m.pageAtOffset(px + clip.rect.top) - 3);
    final rects = <Rect>[];
    final width = m.contentWidth;
    final left = ((_containerWidth ?? width) - width) / 2;
    for (var i = first; i < feed.length; i++) {
      final inset = m.leadingInsetAt(i);
      final top = m.offsetToPage(i + 1) + inset - px;
      if (top > clip.rect.bottom) break;
      rects.add(Rect.fromLTWH(left, top, width, m.extentForRatio(m.ratioAt(i))));
    }
    final copies = lensLayout(rects, clip, t);
    final defaults = _defaults;
    final media = MediaQuery.sizeOf(context);
    return Positioned.fromRect(
      rect: clip.rect,
      child: IgnorePointer(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(clip.radius),
          child: Transform.scale(
            scale: t.scale,
            origin: t.origin - clip.rect.topLeft,
            child: SizedBox.fromSize(
              size: clip.rect.size,
              child: Stack(clipBehavior: Clip.none, children: [
                for (final c in copies)
                  Positioned.fromRect(
                    rect: c.rect,
                    child: _cropped(
                      first + c.index,
                      ReaderPageImage(
                      imageUrl: feed.pages[first + c.index].imageUrl,
                      localFile: feed.pages[first + c.index].localFile,
                      alt: '',
                      aspectRatio: m.ratioAt(first + c.index) / _cropAt(feed, first + c.index).width,
                      fitMode: defaults.fitMode,
                      backgroundColor: Colors.transparent,
                      brokenBuilder: widget.slots.brokenPage,
                      cornerRadius: widget.slots.pagedCornerRadius,
                      layoutAxis: defaults.direction.scrollAxis,
                      viewportWidth: _columnWidth(media.width),
                      viewportHeight: media.height,
                    ),),
                  ),
              ],),
            ),
          ),
        ),
      ),
    );
  }

  // ── Auto-scroll ───────────────────────────────────────────────────────────

  void _startAutoScroll() {
    if (_autoScrollActive) return;
    _autoScrollActive = true;
    _lastAutoScrollFrame = null;
    widget.controller.autoScroll.start();
    _scheduleAutoScrollFrame();
  }

  void _stopAutoScroll() {
    _autoScrollActive = false;
    _autoPx = null;
    _lastAutoScrollFrame = null;
    widget.controller.autoScroll.reset(notify: !_disposing);
  }

  void _scheduleAutoScrollFrame() {
    if (!_autoScrollActive || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((timeStamp) {
      if (!_autoScrollActive || !mounted || !_scrollController.hasClients) {
        return;
      }
      final previous = _lastAutoScrollFrame;
      _lastAutoScrollFrame = timeStamp;
      // The first frame only establishes a baseline timestamp; movement starts
      // on the next one so speed is driven by the real elapsed frame time.
      if (previous == null) {
        _scheduleAutoScrollFrame();
        return;
      }
      final speed = _autoPx ?? ref.read(readerUiProvider).autoScrollSpeed;
      final pos = _scrollController.position;
      // The controller owns the 400 ms ramp, pace by dialogue and the touch / drag pauses; long
      // frames are clamped inside it so dropped frames never change the pace.
      final target = pos.pixels + widget.controller.autoScroll.advance(timeStamp - previous, speed);
      if (target >= pos.maxScrollExtent) {
        _scrollController.jumpTo(pos.maxScrollExtent);
        _stopAutoScroll();
        ref.read(readerUiProvider.notifier).stopAutoScroll();
        return;
      }
      _scrollController.jumpTo(target);
      _scheduleAutoScrollFrame();
    });
  }

  // ── Controls visibility ───────────────────────────────────────────────────

  void _showControls() {
    ref.read(readerUiProvider.notifier).setControlsVisible(true);
    _scheduleHideControls();
  }

  void _hideControls() {
    ref.read(readerUiProvider.notifier).setControlsVisible(false);
    _idle.hold();
  }

  /// Arriving at the very bottom of the strip (the chapter's end) shows the menu, so the next-chapter controls are
  /// there, unless the profile turned 'Show menu at chapter end' off. The idle hides it again.
  void _showMenuAtBottom(ScrollPosition position) {
    final atBottom = position.maxScrollExtent > 0 && position.extentAfter < 1;
    if (atBottom && !_atBottom && menuAtChapterEnd(ref.read(readerSettingsProvider))) _showControls();
    _atBottom = atBottom;
  }

  /// [widget.autoHideAfter] untouched, then the menu hides (see [ReaderChromeIdle]).
  void _scheduleHideControls() => _idle.arm();

  // ── Tap handling ──────────────────────────────────────────────────────────

  void _handleTapDown(TapDownDetails details) {
    _tapDownPosition = details.localPosition;
  }

  void _noteTouchDown(PointerDownEvent _) {
    _touchCaughtScroll = _isScrolling ||
        _userScroll ||
        DateTime.now().difference(_lastScrollEnd).inMilliseconds < _postScrollCooldownMs;
  }

  /// A tap for the skin's [ReaderEngineOptions.tapHandler], after the same scroll cooldown the
  /// built-in rules use. The classifier tells single from double with the skin's window and slop.
  void _dispatchSkinTap(Offset pos) {
    final handler = widget.options.tapHandler;
    if (handler == null) return;
    final sinceLastScroll =
        DateTime.now().difference(_lastScrollEnd).inMilliseconds;
    if (_touchCaughtScroll || _isScrolling || sinceLastScroll < _postScrollCooldownMs) return;
    final kind = _tapClassifier.classify(pos, DateTime.now());
    handler(
      ReaderTapInfo(
        position: pos,
        size: Size(_containerWidth ?? 400, _containerHeight ?? 800),
        kind: kind,
      ),
    );
  }

  void _handleTap() {
    final pos = _tapDownPosition;
    if (pos == null) return;
    if (widget.options.tapHandler != null) {
      // Slop-based taps arrive from the pointer tracker instead.
      if (widget.options.tapSlop == null) _dispatchSkinTap(pos);
      return;
    }

    // Ignore if we're scrolling or within the cooldown after a scroll ends
    final sinceLastScroll =
        DateTime.now().difference(_lastScrollEnd).inMilliseconds;
    if (_touchCaughtScroll || _isScrolling || sinceLastScroll < _postScrollCooldownMs) return;

    final width = _containerWidth ?? 400.0;
    final height = _containerHeight ?? 800.0;
    final ui = ref.read(readerUiProvider);

    // Lock mode: count consecutive centre taps; 5 within 2s unlocks. Edge
    // taps are ignored so paging never happens while locked.
    if (ui.isLocked) {
      final isCenterTap = pos.dx > width * 0.2 &&
          pos.dx < width * 0.8 &&
          pos.dy > height * 0.15 &&
          pos.dy < height * 0.85;
      if (!isCenterTap) return;

      final now = DateTime.now();
      if (now.difference(_lastCenterTapTime).inMilliseconds > 2000) {
        _consecutiveCenterTaps = 0;
      }
      _consecutiveCenterTaps++;
      _lastCenterTapTime = now;

      if (_consecutiveCenterTaps >= 5) {
        ref.read(readerUiProvider.notifier).setLocked(false);
        _haptics.medium();
        _consecutiveCenterTaps = 0;
        if (mounted && context.mounted) {
          widget.onEvent?.call(const ReaderUnlocked());
        }
      }
      return;
    }

    _consecutiveCenterTaps = 0;

    // Double taps are detected manually via timestamps rather than
    // GestureDetector.onDoubleTap, which would add a ~300ms disambiguation
    // delay to every control-button tap and kill the smooth feel.
    final now = DateTime.now();
    final isDouble = now.difference(_lastTapTime).inMilliseconds < _doubleTapMs;
    _lastTapTime = isDouble ? DateTime.fromMillisecondsSinceEpoch(0) : now;

    // The reader's own tap zones, so thumb reach is theirs to retune. Nothing
    // is stored until they pick, which is what keeps the bands mirroring
    // themselves for a right-to-left series.
    final defaults = ref.read(readerDefaultsProvider);
    final zones =
        defaults.tapZones ?? TapZoneConfig.defaultFor(defaults.direction);
    final zone = resolveTapZone(pos.dx, width, zones);

    // The menu zone takes a double tap to open or close the controls: a single
    // touch there is too often the end of a scroll. Pinch zooms.
    if (zone == TapZoneAction.toggle) {
      if (isDouble) ui.controlsVisible ? _hideControls() : _showControls();
      return;
    }
    if (isDouble) {
      _haptics.light();
      ref.read(readerUiProvider.notifier).toggleDoubleTapZoom();
      return;
    }
    if (ui.controlsVisible) {
      _hideControls();
      return;
    }
    _pageBy(forward: zone == TapZoneAction.advance);
  }

  /// Jump to the start of [page].
  ///
  /// Resolved through the same [ReaderPageMetrics] the list is laid out from, so
  /// the scrubber lands exactly where the page counter says it will — a second
  /// estimator here would put the two a page apart on any chapter whose sizes
  /// are not all known yet.
  void _seekToPage(int page) {
    if (!_scrollController.hasClients) return;
    // A restore still homing in would drag the reader straight back off the
    // page they just asked for.
    _abandonPendingRestore();
    final position = _scrollController.position;
    // The scrub rail spans the chapter on screen, not the whole feed — so the
    // page it hands over is chapter-local and has to be placed back into feed
    // coordinates before the geometry can resolve it.
    final flat = widget.feed.startOfChapter(
          _position.chapterIndex,
        ) +
        page -
        1;
    final target = _metrics.offsetToPage(flat + 1);
    _suppressAutoHideUntil =
        DateTime.now().add(const Duration(milliseconds: 600));
    _scrollController.jumpTo(target.clamp(0.0, position.maxScrollExtent));
    // The ruler dragged to the end completes the chapter.
    if (widget.options.autoHide != null && !widget.feed.isEmpty) {
      final chapter = widget.feed.chapters[_position.chapterIndex];
      if (page >= chapter.pages.length) _emitCompleted(chapter);
    }
    // Scrubbing is deliberate interaction with the controls, so keep them up
    // instead of letting the auto-hide close the bar mid-drag.
    _scheduleHideControls();
  }

  /// Animate one viewport (~85%) forward or backward along the reading axis.
  void _pageBy({required bool forward}) {
    if (!_scrollController.hasClients) return;
    _haptics.selection();
    final position = _scrollController.position;
    final delta = position.viewportDimension * 0.85 * (forward ? 1 : -1);
    final target =
        (position.pixels + delta).clamp(0.0, position.maxScrollExtent);
    _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
    );
  }

  bool _onScrollNotification(ScrollNotification notification) {
    final autoHide = widget.options.autoHide;
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _isScrolling = true;
      _userScroll = true;
      _dragging = true;
      _cruiseWatch = false;
      // A manual drag pauses auto-scroll and it stays paused.
      if (_autoScrollActive) widget.controller.autoScroll.manualDrag();
      // The reader has taken over. Abandon a restore that is still homing in
      // rather than yanking them back to the saved offset mid-drag.
      _abandonPendingRestore();
      // Hide controls when the user starts dragging. The skin's thresholds
      // replace this: it hides after a cumulative 24 px down, shows after 56 px up.
      if (autoHide == null && ref.read(readerUiProvider).controlsVisible) {
        _hideControls();
      }
    } else if (notification is ScrollEndNotification) {
      _isScrolling = false;
      _dragging = false;
      if (_userScroll) _lastScrollEnd = DateTime.now();
      _userScroll = false;
      widget.controller.topPull.value = 0;
      widget.controller.endPull.value = 0;
    } else if (notification is ScrollUpdateNotification) {
      _dragging = notification.dragDetails != null;
      // A drag that takes over an app-driven scroll starts no new scroll.
      if (_dragging) _userScroll = true;
      if (autoHide != null) {
        _trackAutoHide(notification.scrollDelta ?? 0, autoHide);
      }
      if (notification.dragDetails != null) {
        final m = notification.metrics;
        final over = m.pixels > m.maxScrollExtent
            ? m.pixels - m.maxScrollExtent
            : m.pixels < m.minScrollExtent
                ? m.pixels - m.minScrollExtent
                : 0.0;
        widget.controller.endPull.value = over > 0 ? over : 0;
        widget.controller.topPull.value = over < 0 ? -over : 0;
      }
    } else if (notification is OverscrollNotification &&
        notification.dragDetails != null) {
      final o = notification.overscroll;
      if (o > 0) {
        widget.controller.endPull.value += o;
      } else if (o < 0) {
        widget.controller.topPull.value += -o;
      }
    }
    return false;
  }

  /// Cumulative forward scroll since the last direction change hides the chrome after
  /// [ReaderAutoHide.hidePx]; never inside the grace of a chapter's first moments, and never after a
  /// programmatic jump the reader asked for. Scrolling back never shows it: only a deliberate double
  /// tap opens the menu.
  void _trackAutoHide(double delta, ReaderAutoHide autoHide) {
    if (delta == 0 || !autoHide.onScroll) return;
    // At the very bottom a pull is the next-chapter gesture, and the chapter end has just shown the menu.
    if (_atBottom) {
      _downAccum = 0;
      return;
    }
    if (DateTime.now().isBefore(_suppressAutoHideUntil)) return;
    if (delta < 0) {
      _downAccum = 0;
      return;
    }
    _downAccum += delta;
    if (ref.read(readerUiProvider).controlsVisible &&
        _downAccum >= autoHide.hidePx &&
        DateTime.now().difference(_openedAt) >= autoHide.grace) {
      _downAccum = 0;
      _hideControls();
    }
  }

  // ── Zoom, pinch and pan ───────────────────────────────────────────────────

  /// Sets the zoom to [target] keeping the content point under [focal] fixed: the vertical offset
  /// is corrected in the same frame the new zoom lays out in, and the pan follows the same rule.
  void _applyZoom(double target, Offset focal) {
    final ui = ref.read(readerUiProvider);
    final old = ui.zoomLevel;
    if ((target - old).abs() < 1e-6) return;
    final hasClients = _scrollController.hasClients;
    final offset = hasClients ? _scrollController.offset : 0.0;
    final width =
        _columnWidth(_containerWidth ?? MediaQuery.sizeOf(context).width);
    final center = (_containerWidth ?? width) / 2;
    ref.read(readerUiProvider.notifier).setZoom(target, clamp: false);
    if (hasClients) {
      _scrollController.applyExtentCorrection(
          focalOffset(offset, focal.dy, old, target) - offset,);
    }
    if (target > 1) {
      final u = (focal.dx - center - _panX.value) / old;
      final pan = focal.dx - center - u * target;
      final limit = (target - 1) * width / 2;
      _panX.value = pan.clamp(-limit, limit);
    } else {
      _panX.value = 0;
    }
  }

  void _animateZoom(double to, Offset focal, Duration duration, Curve curve) {
    _zoomController?.dispose();
    final from = ref.read(readerUiProvider).zoomLevel;
    if (duration == Duration.zero || (to - from).abs() < 1e-6) {
      _zoomController = null;
      _applyZoom(to, focal);
      return;
    }
    final controller = AnimationController(vsync: this, duration: duration);
    _zoomController = controller;
    controller.addListener(() {
      if (!mounted) return;
      _applyZoom(from + (to - from) * curve.transform(controller.value), focal);
    });
    unawaited(controller.forward());
  }

  @override
  void pinchZoom(
    Offset focal,
    double scale,
    double velocity, {
    required double min,
    required double max,
    double? snapStep,
    bool rubberBand = true,
    bool released = false,
  }) {
    _zoomController?.dispose();
    _zoomController = null;
    if (!released) {
      _applyZoom(
          rubberBand
              ? rubberScale(scale, min: min, max: max, d: widget.options.rubberBandMax ?? 0.5)
              : clampZoom(scale, min: min, max: max),
          focal,);
      return;
    }
    final settled =
        snapZoom(clampZoom(scale, min: min, max: max), snapStep ?? 0.1);
    _animateZoom(
        settled, focal, const Duration(milliseconds: 160), Curves.easeOut,);
  }

  @override
  void zoomAt(Offset point, double scale,
      {required Duration duration,
      required Curve curve,
      SpringDescription? spring,}) {
    final target = clampZoom(scale);
    // ponytail: a spring (Glass) runs as a critically damped curve of its settle time; exact
    // spring integration when Glass needs the overshoot.
    final d = spring != null ? const Duration(milliseconds: 380) : duration;
    _animateZoom(
        target, point, d, spring != null ? Curves.easeOutCubic : curve,);
  }

  void _longPressed(Offset at) {
    final cb = widget.options.onPageLongPress;
    if (cb == null || widget.feed.isEmpty || _pointers.length != 1) return;
    if (!mounted || !_scrollController.hasClients) return;
    final flat = _metrics.pageAtOffset(_scrollController.offset + at.dy);
    final pos = _positionAt(flat - 1);
    cb(widget.feed.chapters[pos.chapterIndex].id, pos.page);
  }

  void _onPointerDown(PointerDownEvent e) {
    if (_autoScrollActive) widget.controller.autoScroll.touchDown();
    _pointers[e.pointer] = e.localPosition;
    _tapDown = _pointers.length == 1
        ? (position: e.localPosition, at: DateTime.now())
        : null;
    if (widget.options.pinch && _pointers.length == 2) {
      final pts = _pointers.values.toList();
      _pinchStart = (
        distance: (pts[0] - pts[1]).distance,
        zoom: ref.read(readerUiProvider).zoomLevel,
      );
      _pinchFocal = (pts[0] + pts[1]) / 2;
      _pinching.value = true;
    }
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.localPosition;
    final down = _tapDown;
    final slop = widget.options.tapSlop;
    if (down != null &&
        slop != null &&
        (e.localPosition - down.position).distance > slop) {
      _tapDown = null;
    }
    final start = _pinchStart;
    if (start != null && _pointers.length >= 2) {
      final pts = _pointers.values.take(2).toList();
      final dist = (pts[0] - pts[1]).distance;
      _pinchFocal = (pts[0] + pts[1]) / 2;
      if (start.distance > 0) {
        pinchZoom(_pinchFocal, start.zoom * dist / start.distance, 0,
            min: widget.options.pinchMin ?? kZoomMin,
            max: widget.options.pinchMax ?? kZoomMax,);
      }
    } else if (widget.options.pinch && _pointers.length == 1) {
      final ui = ref.read(readerUiProvider);
      if (ui.zoomLevel > 1) {
        final limit =
            (ui.zoomLevel - 1) * _columnWidth(_containerWidth ?? 0) / 2;
        _panX.value = (_panX.value + e.delta.dx).clamp(-limit, limit);
      }
    }
  }

  void _onPointerUp(PointerUpEvent e) {
    final wasTap = _pointers.length == 1 ? _tapDown : null;
    _pointers.remove(e.pointer);
    if (_pointers.isEmpty) widget.controller.autoScroll.touchUp();
    _endPinchIfDone();
    final slop = widget.options.tapSlop;
    if (wasTap != null &&
        slop != null &&
        DateTime.now().difference(wasTap.at) <
            const Duration(milliseconds: 350)) {
      _dispatchSkinTap(e.localPosition);
    }
    _tapDown = null;
  }

  void _onPointerCancel(PointerCancelEvent e) {
    _pointers.remove(e.pointer);
    if (_pointers.isEmpty) widget.controller.autoScroll.touchUp();
    _tapDown = null;
    _endPinchIfDone();
  }

  void _endPinchIfDone() {
    if (_pinchStart != null && _pointers.length < 2) {
      final zoom = ref.read(readerUiProvider).zoomLevel;
      _pinchStart = null;
      pinchZoom(_pinchFocal, zoom, 0,
          min: widget.options.pinchMin ?? kZoomMin,
          max: widget.options.pinchMax ?? kZoomMax,
          released: true,);
      _pinching.value = false;
    }
  }

  // ── Bookmark ──────────────────────────────────────────────────────────────

  /// Bookmark the exact spot on screen, in ONE action.
  ///
  /// Nothing is asked for: the page, the offset within it and the chapter's
  /// page count are all things the reader already knows, and a dialog would
  /// only be a chance to get them wrong. The note is the optional part and is
  /// added afterwards, from the Bookmarks screen.
  ///
  /// `true` when the bookmark was stored.
  Future<bool> _handleBookmark() async {
    final addBookmark = widget.onAddBookmark;
    if (addBookmark == null || _bookmarkPending || widget.feed.isEmpty) {
      return false;
    }
    setState(() => _bookmarkPending = true);
    try {
      final flat = anchorAtOffset(
        _metrics,
        _scrollController.hasClients ? _scrollController.offset : 0.0,
      );
      // The anchor is resolved from the geometry, not read off
      // [_position]: that is updated on a scroll callback and
      // can be a frame behind a fling that is still settling, and a bookmark
      // one page away from where the reader is looking is the whole failure
      // this feature exists to avoid.
      final position = _positionAt(flat.page - 1);
      final chapter = widget.feed.chapters[position.chapterIndex];
      final anchor = (page: position.page, fraction: flat.fraction);
      await _persistProgress(chapter, position.page);
      final success = await addBookmark(chapter, anchor);
      if (!success) return false;
      (_savedAnchors[chapter.id] ??= []).add(anchor);
      if (!mounted || !context.mounted) return true;
      _publish();
      _haptics.light();
      final percent = bookmarkPositionPercent(
        anchor.page,
        anchor.fraction,
        chapter.pages.length,
      );
      widget.onEvent?.call(
        ReaderBookmarkSaved(page: anchor.page, percent: percent),
      );
      return true;
    } finally {
      if (mounted) {
        setState(() => _bookmarkPending = false);
      }
    }
  }

  // ── Engine state ──────────────────────────────────────────────────────────

  /// How far through its own page the reading line is — the same geometry a
  /// bookmark is measured with. At the very end of the list, where the reading
  /// page is forced to the last one, the reader is through it.
  double _readingFraction(double scrollOffset, ReaderFeedPosition position) {
    if (widget.feed.isEmpty) return 0;
    final probe = anchorAtOffset(_metrics, scrollOffset);
    final probeIndex = probe.page - 1;
    if (probeIndex == position.flatIndex) return probe.fraction;
    return probeIndex < position.flatIndex ? 1.0 : 0.0;
  }

  ReaderNextState _nextState() {
    final feed = widget.feed;
    // Stitched below already: nothing to wait for.
    if (feed.chapters.length - 1 > _position.chapterIndex) {
      return ReaderNextState.ready;
    }
    if (_loadingNext) return ReaderNextState.loading;
    final hasNext = widget.onNextChapter != null;
    // A next chapter exists but would not stitch in (the band offers Try again), as opposed to
    // the last chapter of a series, which has nothing to fail to load.
    if (hasNext &&
        _extendCompleted &&
        feed.chapters.isNotEmpty &&
        feed.chapters.last.id == _extendFromLastId) {
      return ReaderNextState.failed;
    }
    return hasNext ? ReaderNextState.ready : ReaderNextState.none;
  }

  List<ReaderAnchor> _bookmarksFor(String chapterId) {
    final given = widget.bookmarkAnchors[chapterId];
    final saved = _savedAnchors[chapterId];
    if (saved == null) return given ?? const [];
    if (given == null) return List.unmodifiable(saved);
    return List.unmodifiable([...given, ...saved]);
  }

  /// Hand the chrome the reader as it stands. The controller notifies only
  /// when this differs from what it already holds.
  void _publish() {
    final feed = widget.feed;
    final ui = ref.read(readerUiProvider);
    final position = _position;
    final chapter = feed.isEmpty ? null : feed.chapters[position.chapterIndex];
    final pageCount = position.pageCount <= 0 ? 1 : position.pageCount;
    final old = widget.controller.value;
    widget.controller.value = ReaderEngineState(
      chapterId: chapter?.id ?? '',
      chapterTitle: position.chapterTitle,
      chapterIndex: position.chapterIndex,
      page: position.page,
      pageCount: position.pageCount,
      progress: ReaderEngineState.quantiseProgress(
        ((position.page - 1) + _pageFraction) / pageCount,
      ),
      atStart: _atStart,
      atEnd: _atEnd,
      hasPrevious: widget.onPreviousChapter != null,
      hasNext: widget.onNextChapter != null,
      loadedChapterIds: [for (final c in feed.chapters) c.id],
      nextState: _nextState(),
      bookmarks: chapter == null ? const [] : _bookmarksFor(chapter.id),
      zoom: ui.zoomLevel,
      autoScrolling: ui.autoScrollEnabled,
      autoScrollSpeed: ui.autoScrollSpeed,
      chromeVisible: ui.controlsVisible,
      locked: ui.isLocked,
      furtherElsewhere: _furtherElsewhere,
      readAll: _readAllState(),
      currentPageSample: old.currentPageSample,
      scrollVelocity: old.scrollVelocity,
      seamProgress: old.seamProgress,
      overscrollExtent: old.overscrollExtent,
      panelBoxes: panelBoxesOf(widget.controller.ambient.panels.value[position.page]),
    );
    _feedAmbient();
  }

  /// Hands the ambient duties (page tint, panel analysis) the page under the reading line.
  void _feedAmbient() {
    if (widget.feed.isEmpty || !_scrollController.hasClients) return;
    final v = widget.controller.value;
    final ambient = widget.controller.ambient..pageCount = v.pageCount;
    final page = pageAtReadingLine();
    final key = (v.chapterId, page);
    if (key == _lastAmbientKey) return;
    _lastAmbientKey = key;
    ambient.onPage(v.chapterId, page);
  }

  (String, int)? _lastAmbientKey;

  // ── Geometry (ReaderGeometryHost) ─────────────────────────────────────────

  @override
  Rect get viewportRect => Rect.fromLTWH(0, 0, _containerWidth ?? 0, _containerHeight ?? 0);

  @override
  Offset? pageToViewport(int page, double x, double y) {
    if (widget.feed.isEmpty || !_scrollController.hasClients) return null;
    final chapterId = widget.controller.value.chapterId;
    final flat = widget.feed.flatIndexOf(chapterId: chapterId, page: page);
    if (flat == null) return null;
    final m = _metrics;
    final top = m.offsetToPage(flat + 1) + m.leadingInsetAt(flat) - _scrollController.offset;
    final height = m.extentForRatio(m.ratioAt(flat));
    final width = m.contentWidth;
    final left = ((_containerWidth ?? width) - width) / 2;
    final crop = _cropAt(widget.feed, flat);
    return Offset(left + (x - crop.left) / crop.width * width, top + y * height);
  }

  ReadAllState? _readAllState() {
    final keys = widget.options.readAllKeys;
    if (keys == null || widget.feed.isEmpty) return null;
    final id = widget.feed.chapters[_position.chapterIndex].id;
    final at = keys.indexOf(id);
    return ReadAllState(
      index: at < 0 ? _position.chapterIndex + 1 : at + 1,
      total: keys.length,
      boundaries: [for (var c = 1; c < widget.feed.chapters.length; c++) widget.feed.startOfChapter(c)],
    );
  }

  // ── Engine commands ───────────────────────────────────────────────────────

  @override
  void seekToPage(int page) => _seekToPage(page);

  @override
  void jumpToPage(int page, {bool glide = false}) =>
      _jumpToPage(page, glide: glide);

  void _jumpToPage(int page, {required bool glide}) {
    if (!glide) {
      _seekToPage(page);
      return;
    }
    if (!_scrollController.hasClients) return;
    _abandonPendingRestore();
    _suppressAutoHideUntil =
        DateTime.now().add(const Duration(milliseconds: 600));
    final flat = widget.feed.startOfChapter(_position.chapterIndex) + page - 1;
    final target = _metrics
        .offsetToPage(flat + 1)
        .clamp(0.0, _scrollController.position.maxScrollExtent);
    unawaited(
      _scrollController.animateTo(
        target,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  @override
  void scrollByViewport(double fraction,
      {required Duration duration, required Curve curve,}) {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    final target = (position.pixels + position.viewportDimension * fraction)
        .clamp(0.0, position.maxScrollExtent);
    if (duration == Duration.zero) {
      _scrollController.jumpTo(target);
    } else {
      unawaited(_scrollController.animateTo(target,
          duration: duration, curve: curve,),);
    }
  }

  @override
  void seekToChapter(int chapterIndex) {
    if (!_scrollController.hasClients ||
        chapterIndex < 0 ||
        chapterIndex >= widget.feed.chapters.length) {
      return;
    }
    _abandonPendingRestore();
    _suppressAutoHideUntil =
        DateTime.now().add(const Duration(milliseconds: 600));
    final target =
        _metrics.offsetToPage(widget.feed.startOfChapter(chapterIndex) + 1);
    _scrollController
        .jumpTo(target.clamp(0.0, _scrollController.position.maxScrollExtent));
  }

  @override
  void setAutoScrollSpeedX(double speedX) => ref
      .read(readerUiProvider.notifier)
      .setAutoScrollSpeed(autoScrollPxPerSecondX(
          speedX, _containerHeight ?? MediaQuery.sizeOf(context).height,),);

  @override
  void reportServerProgress({
    required String chapterKey,
    required double? chapterNumber,
    required int lastPage,
    required bool advanced,
  }) {
    final next = advanced
        ? null
        : FurtherElsewhere(
            chapterKey: chapterKey,
            chapterNumber: chapterNumber,
            lastPage: lastPage,);
    if (next == _furtherElsewhere) return;
    _furtherElsewhere = next;
    _publish();
  }

  @override
  void pageBy({required bool forward}) => _pageBy(forward: forward);

  /// Chapter navigation routed through a haptic tick so every entry point —
  /// edge prompt, bottom bar, keyboard shortcut — feels the same.
  @override
  void nextChapter() {
    final onNext = widget.onNextChapter;
    if (onNext == null) return;
    _haptics.light();
    onNext();
  }

  @override
  void previousChapter() {
    final onPrevious = widget.onPreviousChapter;
    if (onPrevious == null) return;
    _haptics.light();
    onPrevious();
  }

  @override
  void toggleAutoScroll() =>
      ref.read(readerUiProvider.notifier).toggleAutoScroll();

  @override
  void setAutoScrollSpeed(double pxPerSecond) =>
      ref.read(readerUiProvider.notifier).setAutoScrollSpeed(pxPerSecond);

  @override
  void zoomIn() => ref.read(readerUiProvider.notifier).zoomIn();

  @override
  void zoomOut() => ref.read(readerUiProvider.notifier).zoomOut();

  @override
  void resetZoom() => ref.read(readerUiProvider.notifier).resetZoom();

  @override
  void toggleDoubleTapZoom() =>
      ref.read(readerUiProvider.notifier).toggleDoubleTapZoom();

  @override
  Future<bool> bookmark() => _handleBookmark();

  @override
  void turnTo(
    int page, {
    PageTurn kind = PageTurn.cut,
    required Duration slideDuration,
    required Curve slideCurve,
    required Duration fadeDuration,
  }) =>
      // The strip has no page turn: every kind is a jump to the page.
      _jumpToPage(page, glide: false);

  @override
  int pageAtReadingLine() {
    if (!_scrollController.hasClients || widget.feed.isEmpty) return _position.page;
    final p = _scrollController.position;
    final flat = _metrics.pageAtOffset(p.pixels + p.viewportDimension * 0.38);
    final pos = _positionAt(flat - 1);
    return pos.chapterIndex == _position.chapterIndex ? pos.page : _position.page;
  }

  @override
  void showChrome() => _showControls();

  @override
  void hideChrome() => _hideControls();

  @override
  void holdChrome() => _idle.hold();

  @override
  void scheduleHideChrome() {
    if (mounted) _scheduleHideControls();
  }

  // ── Page item builder ─────────────────────────────────────────────────────

  Widget _buildPageItem({
    required int index,
    required ReaderPageMetrics metrics,
    required ReaderDefaults defaults,
    required double zoom,
    required double viewportWidth,
    required double viewportHeight,
    required Color backgroundColor,
  }) {
    final feed = widget.feed;
    final page = feed.pages[index];
    final chapter = feed.chapterAt(index);
    final pageNumber = feed.pageWithinChapterAt(index);
    final seamExtent = metrics.leadingInsetAt(index);
    final direction = defaults.direction;
    final fitMode = defaults.fitMode;
    final contentWidthFactor = zoom == 1 ? 1.0 : zoom;
    final maxWidth = zoom <= 1 ? _maxWidth : double.infinity;

    final options = widget.options;
    final heroTag = options.pageHeroTag?.call(chapter.id, pageNumber);
    final epoch = options.pageEpoch?.call(chapter.id, pageNumber) ?? 0;
    var hold = false;
    if (_cropOn && pageCropKey(page).isNotEmpty) {
      final key = _cropKey(feed, index);
      hold = !_crops.containsKey(key) && !_shownWhole.contains(key);
      _wantCrop(index, ResizeImage.resizeIfNeeded(readerDecodeWidth(viewportWidth, _devicePixelRatio), null, _providerFor(page)));
    }
    final pageImageCore = ReaderPageImage(
      key: epoch == 0 ? null : ValueKey('page-epoch-$epoch'),
      imageUrl: page.imageUrl,
      localFile: page.localFile,
      alt: '${chapter.title} page $pageNumber',
      aspectRatio: metrics.ratioAt(index) / _cropAt(feed, index).width,
      hold: hold,
      fitMode: fitMode,
      backgroundColor: backgroundColor,
      brokenBuilder: options.pageStateBuilder == null
          ? widget.slots.brokenPage
          : (context, retry) => options.pageStateBuilder!(
              context, pageNumber, PageStatus.broken, null, retry,),
      loadingBuilder: options.pageStateBuilder == null
          ? null
          : (context) => options.pageStateBuilder!(
              context, pageNumber, PageStatus.placeholder, null, () {},),
      cornerRadius: widget.slots.pagedCornerRadius,
      layoutAxis: direction.scrollAxis,
      viewportWidth: viewportWidth,
      viewportHeight: viewportHeight,
      priority: index < 2,
      // Debug diagnostic only: what the source said this page is, so a decode
      // that comes back a different shape can be named rather than guessed at.
      declaredWidth: page.width,
      declaredHeight: page.height,
      // No per-decode callback: a page loading changes nothing this reader
      // derives from geometry. Extents are forced from [metrics] and the
      // scrollable range from the delegate's own total, so an arriving bitmap
      // moves nothing — and running the whole scroll pipeline (an O(N) page
      // lookup, two Timer allocations, a prefetch pass) once per decode, for
      // ~20 pages loading at once, was pure overhead on the busiest frames.
      // [_commitPageExtents] already schedules a post-frame `_handleScroll`
      // for the one case that does move the geometry.
      // Already-known sizes need no second resolve.
      onIntrinsicSize: _pageExtents.isResolved(index)
          ? null
          : (pixelWidth, pixelHeight) => _pageExtents.submitMeasuredSize(
                index,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight,
              ),
    );

    final Widget pageImage = heroTag == null ? pageImageCore : Hero(tag: heroTag, child: pageImageCore);
    final overlay = options.pageOverlayBuilder;
    final Widget wholePage = overlay == null
        ? pageImage
        : Stack(
            children: [
              pageImage,
              Positioned.fill(
                child: LayoutBuilder(
                  builder: (context, box) => overlay(context, pageNumber, chapter.id, box.biggest),
                ),
              ),
            ],
          );

    final shownImage = _cropped(index, wholePage);

    // The list forces each item to the extent [metrics] reserved for it, so the
    // clip only ever matters in the single frame between a page decoding at a
    // size nobody predicted and that size being folded into the layout.
    if (direction.isHorizontal) {
      final pageSlot = SizedBox(
        height: viewportHeight,
        width: metrics.extentAt(index) - readerPagedGap - seamExtent,
        child: shownImage,
      );
      return RepaintBoundary(
        child: ClipRect(
          child: Padding(
            padding: const EdgeInsets.only(right: readerPagedGap),
            child: Align(
              child: seamExtent <= 0
                  ? pageSlot
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: seamExtent,
                          height: viewportHeight,
                          child: widget.slots.chapterSeam(
                            context,
                            chapter,
                            Axis.horizontal,
                          ),
                        ),
                        pageSlot,
                      ],
                    ),
            ),
          ),
        ),
      );
    }

    // Vertical (webtoon) mode: no inter-page padding so pages sit flush
    // edge-to-edge. Any earlier gap rendered the backdrop as a seam between
    // pages; letterboxing now uses the backdrop colour inside the page itself.
    // Top-aligned, so a page that turns out taller than reserved grows
    // downward instead of creeping out of both ends of its slot.
    Widget pageSlot = Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: FractionallySizedBox(
          alignment: Alignment.topCenter,
          widthFactor: contentWidthFactor,
          child: shownImage,
        ),
      ),
    );
    if (options.pinch && zoom > 1) {
      // The horizontal pan of a zoomed page: the overflow slides inside the item's clip.
      pageSlot = ValueListenableBuilder<double>(
        valueListenable: _panX,
        builder: (context, x, child) =>
            Transform.translate(offset: Offset(x, 0), child: child),
        child: pageSlot,
      );
    }
    if (options.gapPx > 0) {
      // 8 px of ground between pages, drawn over the foot of the page so the extents stay exact.
      pageSlot = Stack(
        children: [
          pageSlot,
          Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: options.gapPx,
              child: ColoredBox(color: backgroundColor),),
        ],
      );
    }
    Widget bandFor(BandKind kind) => options.bandBuilder!(
          context,
          kind,
          from: kind == BandKind.seam && index > 0
              ? feed.chapterAt(index - 1).title
              : chapter.title,
          to: kind == BandKind.seam ? chapter.title : chapter.previousChapterId,
        );
    final isTopBand = index == 0 &&
        options.topBandExtent > 0 &&
        widget.onPreviousChapter != null;

    final item = RepaintBoundary(
      child: ClipRect(
        // The seam rides on the page it precedes rather than being a list item
        // of its own: the geometry already reserved exactly [seamExtent] above
        // this page (see ReaderPageMetrics.leadingInsets), so nothing about the
        // offsets, the counter or the scrub rail has to know a divider exists.
        child: seamExtent <= 0
            ? pageSlot
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    height: seamExtent,
                    child: options.bandBuilder != null
                        ? bandFor(isTopBand
                            ? (_loadingPrevious
                                ? BandKind.topLoading
                                : BandKind.top)
                            : BandKind.seam,)
                        : widget.slots.chapterSeam(
                            context,
                            chapter,
                            Axis.vertical,
                          ),
                  ),
                  pageSlot,
                ],
              ),
      ),
    );
    return options.pageSemantics?.call(context, chapter, pageNumber, item) ??
        item;
  }

  /// The credits and the next-chapter band after the feed's last page.
  Widget _buildFooter(BuildContext context) {
    final options = widget.options;
    final feed = widget.feed;
    if (feed.isEmpty) return const SizedBox.shrink();
    final chapter = feed.chapters.last;
    final limitedUntil = ref.watch(readerRateLimitedUntilProvider);
    final limitedFor = limitedUntil?.difference(DateTime.now());
    final rateLimited = limitedFor != null && limitedFor > Duration.zero;
    final band = switch (_nextState()) {
      ReaderNextState.loading => BandKind.nextLoading,
      ReaderNextState.failed when rateLimited => BandKind.rateLimited,
      ReaderNextState.failed => BandKind.nextFailed,
      ReaderNextState.none when options.offline => BandKind.offlineEnd,
      _ => null,
    };
    return OverflowBox(
      alignment: Alignment.topCenter,
      minHeight: 0,
      maxHeight: double.infinity,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (options.creditsBuilder != null)
            options.creditsBuilder!(
                context, chapter, chapter.nextChapterId, options.creditsMode,),
          if (band != null && options.bandBuilder != null)
            options.bandBuilder!(context, band, from: chapter.title, retryIn: band == BandKind.rateLimited ? limitedFor : null),
        ],
      ),
    );
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final defaults = ref.watch(readerDefaultsProvider);
    ref.listen<ReaderDefaults>(readerDefaultsProvider, (previous, next) {
      if (previous?.keepScreenAwake != next.keepScreenAwake) {
        unawaited(_syncWakelock(next.keepScreenAwake));
      }
      if ((previous?.autoNextChapter ?? false) && !next.autoNextChapter) {
        _autoNextTimer?.cancel();
        _autoNextTimer = null;
      }
      if (previous?.refreshRate != next.refreshRate) {
        _syncRefreshRate(next.refreshRate);
      }
      if (previous?.volumeKeyNavigation != next.volumeKeyNavigation) {
        unawaited(_syncVolumeKeyNav(next.volumeKeyNavigation));
      }
    });

    // Start or stop auto-scroll when the toggle changes.
    ref.listen<bool>(
      readerUiProvider.select((s) => s.autoScrollEnabled),
      (_, enabled) {
        if (enabled) {
          _startAutoScroll();
        } else {
          _stopAutoScroll();
        }
      },
    );

    // Every other reader-UI change (controls, lock, auto-scroll) reaches the
    // chrome through the published state, never through a rebuild of this
    // widget and its expensive ListView.
    ref.listen<ReaderUiState>(readerUiProvider, (_, __) => _publish());

    // Watch only zoom level.
    final zoomLevel = ref.watch(readerUiProvider.select((s) => s.zoomLevel));
    final options = widget.options;
    final legacyBackground =
        ref.watch(readerFilterProvider.select((f) => f.background));
    final readerBackground = (color: options.ground ?? legacyBackground.color);
    // Sepia/grayscale tone. ``null`` for Normal so the default path adds no
    // ColorFiltered layer (and therefore no saveLayer) around the page list.
    final legacyTone =
        ref.watch(readerFilterProvider.select((f) => f.colorMode.colorFilter));
    final toneFilter = switch (options.colourFilter) {
      null => legacyTone,
      ReaderColourFilter.none => null,
      ReaderColourFilter.sepia => ReaderColorMode.sepia.colorFilter,
      ReaderColourFilter.grey => ReaderColorMode.grayscale.colorFilter,
    };
    final mediaSize = MediaQuery.sizeOf(context);
    final columnWidth = _columnWidth(mediaSize.width);
    final hasFooter = options.footerExtent > 0 &&
        (options.creditsBuilder != null || options.bandBuilder != null);

    _containerWidth = mediaSize.width;
    _containerHeight = mediaSize.height;
    _devicePixelRatio = MediaQuery.devicePixelRatioOf(context);

    final direction = defaults.direction;
    // Leading padding is always [readerListLeadingPadding] in *scroll* terms —
    // which for a right-to-left chapter is the right-hand side, because the list
    // is reversed. Getting this the wrong way round would offset every page
    // jump by the difference between the two.
    final listPadding = switch (direction) {
      ReadingDirection.vertical => const EdgeInsets.only(
          top: readerListLeadingPadding,
          bottom: readerListTrailingPadding,
        ),
      ReadingDirection.leftToRight => const EdgeInsets.only(
          left: readerListLeadingPadding,
          right: readerListTrailingPadding,
        ),
      ReadingDirection.rightToLeft => const EdgeInsets.only(
          right: readerListLeadingPadding,
          left: readerListTrailingPadding,
        ),
    };

    final metrics = _metricsFor(
      direction: direction,
      fitMode: defaults.fitMode,
      viewportWidth: columnWidth,
      viewportHeight: mediaSize.height,
      zoom: zoomLevel,
    );
    final pageCount = widget.feed.length;

    // Page list — wrapped in RepaintBoundary so overlay repaints (controls,
    // indicators) never propagate into the image tiles. Optionally wrapped in
    // a single ColorFiltered layer for sepia/grayscale tone.
    //
    // Every item is forced to the extent [metrics] reserved for it rather than
    // being measured after the fact. That is what makes a page's height a
    // decision instead of a surprise: a page whose image has not arrived still
    // occupies exactly the space it will occupy once it has, and the offsets a
    // page jump resolves to are the offsets the list actually uses.
    Widget pageList = RepaintBoundary(
      child: _PinchPhysics(
        pinching: _pinching,
        enabled: options.pinch,
        builder: (physics) => ListView.custom(
          physics: widget.chapterMode == ReaderChapterMode.single
              ? ChapterEndPhysics(parent: physics ?? const BouncingScrollPhysics(), spring: widget.overscrollReturn)
              : physics,
          key: ValueKey(
            'reader-list-${direction.name}-${defaults.fitMode.name}',
          ),
          controller: _scrollController,
          scrollDirection: direction.scrollAxis,
          reverse: direction.reverseScroll,
          padding: listPadding,
          // Large pre-build window so pages are laid out and decoded well before
          // they scroll into view — smoother fast scrolls, lower latency (we
          // prioritise this over memory footprint).
          scrollCacheExtent: const ScrollCacheExtent.pixels(6000),
          // ListView.builder derives this from its item count; the .custom
          // constructor does not, and without it a screen reader loses the
          // "page N of M" framing for the list.
          semanticChildCount: pageCount,
          itemExtentBuilder: (index, _) => index < 0
              ? null
              : index >= pageCount
                  ? (hasFooter && index == pageCount
                      ? options.footerExtent
                      : null)
                  : metrics.extentAt(index),
          childrenDelegate: _ReaderPageDelegate(
            childCount: pageCount + (hasFooter ? 1 : 0),
            totalExtent: metrics.totalPagesExtent +
                (hasFooter ? options.footerExtent : 0),
            metrics: metrics,
            backgroundColor: readerBackground.color,
            signature: (
              options.footerExtent,
              options.creditsMode,
              options.offline,
              options.gapPx,
              options.topBandExtent,
              options.seamExtent,
              options.pageStateBuilder != null,
              _nextState(),
              _loadingPrevious,
              options.slotSignature,
              options.cropBorders,
            ),
            builder: (context, index) => hasFooter && index == pageCount
                ? _buildFooter(context)
                : _buildPageItem(
                    index: index,
                    metrics: metrics,
                    defaults: defaults,
                    zoom: zoomLevel,
                    viewportWidth: columnWidth,
                    viewportHeight: mediaSize.height,
                    backgroundColor: readerBackground.color,
                  ),
          ),
        ),
      ),
    );
    if (toneFilter != null) {
      pageList = ColorFiltered(colorFilter: toneFilter, child: pageList);
    }
    if (options.pageLayerBuilder != null) {
      pageList = options.pageLayerBuilder!(context, pageList);
    }
    if (columnWidth < mediaSize.width) {
      // The tablet column and the side margins: the strip is centred, the ground shows either side.
      pageList = Align(
        alignment: Alignment.topCenter,
        child: SizedBox(width: columnWidth, child: pageList),
      );
    }
    if (options.pinch || options.tapSlop != null || options.onPageLongPress != null) {
      pageList = Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: options.onPageLongPress == null
            ? pageList
            : RawGestureDetector(
                behavior: HitTestBehavior.translucent,
                gestures: {
                  ReaderLongPressRecognizer: GestureRecognizerFactoryWithHandlers<ReaderLongPressRecognizer>(
                    // 450 ms hold; a drag past the 8 px slop hands the touch to scrolling.
                    ReaderLongPressRecognizer.new,
                    (r) => r.onLongPressStart = (d) => _longPressed(d.localPosition),
                  ),
                },
                child: pageList,
              ),
      );
    }

    return ProviderScope(
      overrides: [readerEngineProvider.overrideWithValue(widget.controller)],
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScrollNotification,
        child: _idle.wrap(Listener(
          // An ancestor of the strip, so the strip's own pointer-down (which catches a fling and
          // ends the scroll) has run by the time this one asks whether it was moving.
          behavior: HitTestBehavior.translucent,
          onPointerDown: _noteTouchDown,
          child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: _handleTapDown,
          onTap: _handleTap,
          child: _wheelListener(Stack(
            children: [
              // Animated page backdrop — cross-fades when the reader
              // background (Dark / AMOLED / Paper) changes, so it never
              // hard-cuts behind the letterboxed pages.
              Positioned.fill(
                child: AnimatedContainer(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 300),
                  curve: Curves.easeOut,
                  color: readerBackground.color,
                ),
              ),
              pageList,
              _buildLens(),
              // Everything over the pages is the chrome's, rebuilt only when
              // the published state changes — never the page list.
              Positioned.fill(
                child: ValueListenableBuilder<ReaderEngineState>(
                  valueListenable: widget.controller,
                  builder: (context, state, _) =>
                      widget.chromeBuilder(context, state),
                ),
              ),
            ],
          ),),
        ),
        ),),
      ),
    );
  }
}

/// Lets a skin turn one-finger scrolling off while two fingers are down (the pinch), without
/// rebuilding anything but the list wrapper.
class _PinchPhysics extends StatelessWidget {
  const _PinchPhysics(
      {required this.pinching, required this.enabled, required this.builder,});

  final ValueNotifier<bool> pinching;
  final bool enabled;
  final Widget Function(ScrollPhysics? physics) builder;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return builder(null);
    return ValueListenableBuilder<bool>(
      valueListenable: pinching,
      builder: (context, on, _) =>
          builder(on ? const NeverScrollableScrollPhysics() : null),
    );
  }
}

/// Page delegate that reports the chapter's exact total extent.
///
/// Left to itself a lazy list extrapolates its scrollable range from the average
/// height of the handful of children it happens to have laid out, so
/// `maxScrollExtent` — and therefore where a page jump or the scrub rail lands —
/// keeps moving as you read. Every page's extent is already known here, so hand
/// over the real sum and the range stops drifting.
class _ReaderPageDelegate extends SliverChildBuilderDelegate {
  _ReaderPageDelegate({
    required NullableIndexedWidgetBuilder builder,
    required int childCount,
    required this.totalExtent,
    required this.metrics,
    required this.backgroundColor,
    this.signature,
  }) : super(
          builder,
          childCount: childCount,
          // Each page carries its own RepaintBoundary already.
          addRepaintBoundaries: false,
          // Nothing in a page's subtree dispatches a KeepAliveNotification, so
          // the AutomaticKeepAlive wrapper is one extra StatefulWidget per live
          // page for a mechanism this list never uses.
          addAutomaticKeepAlives: false,
        );

  final double totalExtent;

  /// The geometry the builder closed over. Held only to compare against the
  /// previous delegate — see [shouldRebuild].
  final ReaderPageMetrics metrics;
  final Color backgroundColor;

  /// Everything else the builder reads (the skin's footer, bands and gap), compared by value.
  final Object? signature;

  @override
  double? estimateMaxScrollOffset(
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
  ) =>
      totalExtent;

  /// [SliverChildBuilderDelegate] answers this `true` unconditionally, which
  /// means every rebuild of the reader rebuilds every page currently in the
  /// list's 6000 px cache window — around twenty of them. Most reader rebuilds
  /// cannot have changed a page: a bookmark toggle, a colour-filter change, a
  /// provider emitting an unrelated value.
  ///
  /// Everything the builder reads is either in [metrics] (direction, fit mode,
  /// viewport, zoom, and the page ratios themselves — a new instance is
  /// created for any change to those, and for a feed that changed shape) or is
  /// [backgroundColor]. If those two are unchanged the builder would produce
  /// identical widgets, so there is nothing to do.
  @override
  bool shouldRebuild(covariant SliverChildDelegate oldDelegate) {
    if (oldDelegate is! _ReaderPageDelegate) return true;
    return childCount != oldDelegate.childCount ||
        !identical(metrics, oldDelegate.metrics) ||
        backgroundColor != oldDelegate.backgroundColor ||
        signature != oldDelegate.signature;
  }
}

/// A friction fling (`v <- v 0.998^ms`) that stops below 20 px/s or at the chapter's edge.
class _ClampedFriction extends FrictionSimulation {
  _ClampedFriction(double x, double v, this.lo, this.hi)
      : super(math.pow(0.998, 1000).toDouble(), x, v, tolerance: const Tolerance(velocity: 20));
  final double lo, hi;

  @override
  double x(double time) => super.x(time).clamp(lo, hi);

  @override
  bool isDone(double time) => super.isDone(time) || x(time) <= lo || x(time) >= hi;
}
