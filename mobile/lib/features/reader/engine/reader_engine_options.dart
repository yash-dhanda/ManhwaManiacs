import 'package:flutter/widgets.dart';
import 'package:manhwamaniacs/features/reader/engine/tap_classifier.dart';
import 'package:manhwamaniacs/features/reader/models/reader_chapter.dart';
import 'package:manhwamaniacs/features/reader/models/reader_feed.dart';

/// What a page box holds when it has no picture.
enum PageStatus { placeholder, broken }

/// The bands the strip carries between and around chapters.
enum BandKind {
  seam,
  top,
  topLoading,
  nextLoading,
  nextFailed,
  offlineEnd,
  rateLimited
}

/// How much of the chapter-end credits shows: one line in a continuous strip, the full block
/// (with the Coming up card and pull to continue) when the next chapter is not stitched below.
enum CreditsMode { compact, full }

/// The tone applied to the pages, through the matrices of `reader_filter_provider.dart`.
enum ReaderColourFilter { none, sepia, grey }

/// A tap, as the skin sees it: where, on what size, single or the second of a double.
class ReaderTapInfo {
  const ReaderTapInfo(
      {required this.position, required this.size, required this.kind,});
  final Offset position;
  final Size size;
  final TapKind kind;
}

/// Replaces the engine's built-in tap rules (lock counting, double-tap zoom, tap zones and the
/// chrome toggle) with the skin's. Called after the scroll cooldown filter.
typedef ReaderTapHandler = void Function(ReaderTapInfo info);

/// Drawn inside a page's reserved box while it has no picture: [PageStatus.placeholder] while it
/// loads, [PageStatus.broken] when it failed ([retry] refetches that image only).
typedef PageStateBuilder = Widget Function(
  BuildContext context,
  int page,
  PageStatus status,
  String? reason,
  VoidCallback retry,
);

/// A band of the strip. [from] and [to] name the chapters either side; [retryIn] is a live
/// countdown for `rateLimited`.
typedef BandBuilder = Widget Function(
  BuildContext context,
  BandKind kind, {
  String? from,
  String? to,
  Duration? retryIn,
});

/// Placed after the feed's last page. [nextChapterId] is null when nothing follows.
typedef CreditsBuilder = Widget Function(
  BuildContext context,
  ReaderChapter chapter,
  String? nextChapterId,
  CreditsMode mode,
);

/// Wraps one page's item in semantics (the skin's "Page 18 of 40" and its recognised text).
typedef PageSemanticsBuilder = Widget Function(BuildContext context, ReaderChapter chapter, int pageNumber, Widget page);

/// Wraps the page list (the skin's warmth layer).
typedef PageLayerBuilder = Widget Function(BuildContext context, Widget pages);

/// The scroll-driven chrome rule of cinematic 8.14.3: hide after a cumulative [hidePx] of
/// downward scroll since the last direction change, never inside the first [grace] of a chapter.
/// Scrolling never shows the chrome (only a double tap does). Off (null) the engine hides on the
/// start of a drag as it always did.
class ReaderAutoHide {
  const ReaderAutoHide(
      {this.hidePx = 24,
      this.grace = const Duration(milliseconds: 800),
      this.onScroll = true,});
  final double hidePx;
  final Duration grace;

  /// False while a screen reader runs: the chrome never hides by scrolling.
  final bool onScroll;
}

/// Presentation and input parameters a skin passes to `ReaderEngineView`. Every default is what
/// the legacy reader does, so a view built without options is unchanged.
class ReaderEngineOptions {
  const ReaderEngineOptions({
    this.ground,
    this.gapPx = 0,
    this.cropBorders = false,
    this.columnWidth,
    this.sideMarginPct = 0,
    this.colourFilter,
    this.doubleTapWindow = const Duration(milliseconds: 280),
    this.doubleTapSlop,
    this.tapSlop,
    this.tapHandler,
    this.autoHide,
    this.pinch = false,
    this.pageStateBuilder,
    this.bandBuilder,
    this.creditsBuilder,
    this.creditsMode = CreditsMode.compact,
    this.seamExtent = kChapterSeamExtent,
    this.topBandExtent = 0,
    this.footerExtent = 0,
    this.offline = false,
    this.pageLayerBuilder,
    this.pageSemantics,
    this.slotSignature,
    this.lifecycleVolumeKeys = false,
    this.pageOverlayBuilder,
    this.onPageLongPress,
    this.readAllKeys,
    this.pageHeroTag,
    this.pageEpoch,
    this.pinchMin,
    this.pinchMax,
    this.rubberBandMax,
    this.legacyWakeAndLock = true,
    this.chromeHeld,
    this.chromeIdleOff,
  });

  /// The colour behind and between pages; null follows the legacy backdrop setting.
  final Color? ground;

  /// 0 or 8 px of ground between pages.
  final double gapPx;

  /// Cut plain white or black borders off the pages.
  final bool cropBorders;

  /// The widest the strip column gets, in logical px (tablets); null is the screen.
  final double? columnWidth;

  /// 0-25 % of the width taken off each side.
  final int sideMarginPct;

  /// Null follows the legacy colour setting.
  final ReaderColourFilter? colourFilter;

  final Duration doubleTapWindow;
  final double? doubleTapSlop;

  /// Largest movement of a tap, in px. When set the engine classifies taps from raw pointers
  /// (slop and duration) instead of `GestureDetector.onTap`, which allows 18 px.
  final double? tapSlop;
  final ReaderTapHandler? tapHandler;
  final ReaderAutoHide? autoHide;

  /// Two-finger pinch with a focal point, and a horizontal pan above 1.0x.
  final bool pinch;
  final PageStateBuilder? pageStateBuilder;
  final BandBuilder? bandBuilder;
  final CreditsBuilder? creditsBuilder;
  final CreditsMode creditsMode;

  /// Height of the band a chapter seam reserves (the legacy 96 px by default).
  final double seamExtent;

  /// Height reserved above the first page when a previous chapter exists (0 = none).
  final double topBandExtent;

  /// Height reserved after the last page for the credits and the next-chapter bands.
  final double footerExtent;

  /// The chapter is read from disk: the footer says the next one is not saved here.
  final bool offline;
  final PageLayerBuilder? pageLayerBuilder;
  final PageSemanticsBuilder? pageSemantics;

  /// Whatever the slot builders read that is not a parameter here (the skin's series data): when it
  /// changes the pages, bands and footer are built again.
  final Object? slotSignature;

  /// Stops volume-key interception while the app is not resumed (Cinematic).
  final bool lifecycleVolumeKeys;

  /// Drawn inside each page's own box, children placed in fractions of [box], so overlays follow
  /// scroll and zoom (OCR outlines).
  final PageOverlayBuilder? pageOverlayBuilder;

  /// A 450 ms press that stayed within 8 px, on [page] (chapter-local) of [chapterId].
  final void Function(String chapterId, int page)? onPageLongPress;

  /// Read-all: every chapter key of the series in order, so the engine can publish `readAll`.
  final List<String>? readAllKeys;

  /// A `Hero` tag for the page the Lightbox is about to open from, null for every other page.
  final Object? Function(String chapterId, int page)? pageHeroTag;

  /// Bumped by `Retry this page`: the page's image is built again (evicted from the cache first).
  final int Function(String chapterId, int page)? pageEpoch;

  /// The strip's two-finger pinch limits; null keeps the legacy 0.5-3.0 (Glass passes 1-3, glass 11).
  final double? pinchMin, pinchMax;

  /// The most a pinch past a limit shows, in scale units (Glass 0.18, glass 4.5); null keeps the legacy 0.5.
  final double? rubberBandMax;

  /// The engine keeps the screen awake from the device value K05 and seeds the lock from K07. A skin that owns both (Glass
  /// reads its per-profile `glass.keepAwake` and `glass.lockControls`) passes false; refresh rate and volume keys stay.
  final bool legacyWakeAndLock;

  /// True while something the skin opened from the menu in its own tree (a popover, a scrub) is up: the menu's idle
  /// countdown (`ReaderChromeIdle`) waits for it. Routes over the reader (sheets, dialogs) are seen without it.
  final bool Function()? chromeHeld;

  /// True when the menu should never hide by itself beyond what the engine sees (the skin's own reduce motion).
  final bool Function()? chromeIdleOff;
}

/// See [ReaderEngineOptions.pageOverlayBuilder].
typedef PageOverlayBuilder = Widget Function(BuildContext context, int page, String chapterKey, Size box);
