import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart' show Material, MaterialType;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/core/keyboard/shortcut_registry.dart' as keys show ShortcutRegistry, shortcutRegistryProvider;
import 'package:manhwamaniacs/features/library/providers/device_online_provider.dart';
import 'package:manhwamaniacs/features/novels/utils/toc_window.dart';
import 'package:manhwamaniacs/features/profiles/utils/api_image_headers.dart';
import 'package:manhwamaniacs/features/sources/providers/source_progress_provider.dart';
import 'package:manhwamaniacs/skins/contract.g.dart';
import 'package:manhwamaniacs/skins/glass/frame.dart';
import 'package:manhwamaniacs/skins/glass/glass/ambient_field.dart';
import 'package:manhwamaniacs/skins/glass/glass/follow_ring.dart';
import 'package:manhwamaniacs/skins/glass/parts/ai/more_like_this_rail.dart';
import 'package:manhwamaniacs/skins/glass/parts/circle/series_circle_row.dart' show SeriesCircleBlock;
import 'package:manhwamaniacs/skins/glass/parts/recommend/recommend_sheet.dart' show openRecommendSheet;
import 'package:manhwamaniacs/skins/glass/primitives/fast_scroll.dart';
import 'package:manhwamaniacs/skins/glass/primitives/glass_button.dart' show GlassButtonIcon;
import 'package:manhwamaniacs/skins/glass/primitives/glyphs_more.dart';
import 'package:manhwamaniacs/skins/glass/primitives/icon_button.dart';
import 'package:manhwamaniacs/skins/glass/primitives/image_viewer.dart';
import 'package:manhwamaniacs/skins/glass/routes/glass_form_route.dart';
import 'package:manhwamaniacs/skins/glass/routes/glass_sheet_route.dart';
import 'package:manhwamaniacs/skins/glass/routes/sheet_registry.dart' show glassSheetRegistered;
import 'package:manhwamaniacs/skins/glass/screens/home/home_common.dart' show paletteOf;
import 'package:manhwamaniacs/skins/glass/screens/series/book_page.dart' show kTocRowExtent;
import 'package:manhwamaniacs/skins/glass/screens/series/chapter_extents.dart';
import 'package:manhwamaniacs/skins/glass/screens/series/chapters_section.dart';
import 'package:manhwamaniacs/skins/glass/screens/series/download_card.dart';
import 'package:manhwamaniacs/skins/glass/screens/series/series_actions.dart';
import 'package:manhwamaniacs/skins/glass/screens/series/series_data.dart';
import 'package:manhwamaniacs/skins/glass/screens/series/series_header.dart';
import 'package:manhwamaniacs/skins/glass/screens/series/series_keys.dart';
import 'package:manhwamaniacs/skins/glass/screens/series/series_sheet_header.dart';
import 'package:manhwamaniacs/skins/glass/screens/series/series_states.dart';
import 'package:manhwamaniacs/skins/glass/shell/focus_policy.dart';
import 'package:manhwamaniacs/skins/glass/transitions/dive.dart';

/// The layout the page takes (glass 8.12 Presentation): the phone sheet, the tablet window (one column, full content width), the
/// 960 px desktop detail window (two columns), or a full page when nothing is beneath.
enum SeriesLayout { phone, tablet, desktop }

SeriesLayout seriesLayoutOf(Size size) {
  if (size.shortestSide < 600) return SeriesLayout.phone;
  return size.width >= 1024 ? SeriesLayout.desktop : SeriesLayout.tablet;
}

/// How far the header block rises onto the band (and gives that room back to the layout).
const double _headerLift = 96;

/// On the phone sheet: the space between the sheet's own header bar and the header block.
const double _sheetHeaderGap = 56;

/// What a page variant (the manga series detail, the book page) contributes to the shared page.
abstract class SeriesVariant {
  /// The header block under (and overlapping) the band.
  Widget header(BuildContext context, SeriesPageState page);

  /// The chapter or contents slivers.
  List<Widget> chapterSlivers(BuildContext context, SeriesPageState page);

  /// What the primary does (Continue dives; the book opens).
  void primary(BuildContext context, SeriesPageState page);
}

/// The Glass series page for both identities (glass 8.12; 8.13 through [variant]).
class GlassSeriesPage extends ConsumerStatefulWidget {
  const GlassSeriesPage({super.key, required this.data, required this.variant, this.focusChapter, this.sheet, this.velocity, this.mature = false});
  final GlassSeriesData data;
  final SeriesVariant variant;
  final String? focusChapter;
  final String? sheet;
  final Offset? velocity;
  final bool mature;

  @override
  ConsumerState<GlassSeriesPage> createState() => SeriesPageState();
}

class SeriesPageState extends ConsumerState<GlassSeriesPage> {
  final chapters = SeriesChapters();
  final commands = SeriesCommands();
  final ring = GlassFollowRingController();
  final bandKey = GlobalKey(debugLabel: 'series band');
  final followKey = GlobalKey(debugLabel: 'series follow');
  final coverKey = GlobalKey(debugLabel: 'series cover');
  final titleFocus = FocusNode(debugLabel: 'series title');
  final ScrollController _own = ScrollController();
  final ValueNotifier<double> leftTop = ValueNotifier(120);
  final Object _shortcutToken = Object();
  late final keys.ShortcutRegistry _shortcuts;
  GlassAmbientSpec? _prevAmbient;
  StateController<GlassAmbientSpec?>? _amb;
  bool _warmed = false;
  bool _titleAway = false;
  StateController<SeriesSheetHeader?>? _header;

  GlassSeriesData get data => widget.data;
  SeriesLayout get layout => seriesLayoutOf(MediaQuery.sizeOf(context));

  /// The page sits in a phone sheet (its scroll view hands off to the sheet).
  bool get inSheet => ModalRoute.of(context) is GlassSheetRoute;

  SeriesActionsLogic get logic => SeriesActionsLogic(context, ref, data, ring: ring, bandKey: bandKey, followKey: followKey);

  @override
  void initState() {
    super.initState();
    _shortcuts = ref.read(keys.shortcutRegistryProvider.notifier);
    chapters.order = initialOrder(ref, data);
    chapters.selection.addListener(_changed);
    chapters.addListener(_changed);
    _own.addListener(() => leftTop.value = math.max(24, 120 - _own.offset));
    _wire();
    Future.microtask(() {
      if (!mounted) return;
      _shortcuts.register(_shortcutToken, seriesShortcutEntries(book: data.novel));
      _ambient();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!inSheet) titleFocus.requestFocus();
      _publishHeader();
      _openSheetParam();
      if (widget.focusChapter != null) jumpTo(widget.focusChapter!);
    });
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(GlassSeriesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data != widget.data) WidgetsBinding.instance.addPostFrameCallback((_) => _publishHeader());
  }

  /// Tells the phone sheet's header which series it carries and whether the big title has scrolled out of view.
  void _publishHeader() {
    if (!mounted || !inSheet) return;
    final StateController<SeriesSheetHeader?> c = _header ?? ref.read(seriesSheetHeaderProvider(ModalRoute.of(context)).notifier);
    _header = c;
    final SeriesSheetHeader next = (data: data, titleScrolledAway: _titleAway);
    if (c.state != next) c.state = next;
  }

  /// Whether the big title's bottom edge has left the page's top; a title whose row is no longer built has left it too.
  bool _titleGone() {
    final title = titleFocus.context?.findRenderObject();
    final page = context.findRenderObject();
    if (page is! RenderBox || !page.hasSize) return false;
    if (title is! RenderBox || !title.attached || !title.hasSize) return true;
    return title.localToGlobal(Offset(0, title.size.height)).dy < page.localToGlobal(Offset.zero).dy + 8;
  }

  bool _checkQueued = false;

  /// A scroll notification arrives before the frame's layout, so the title's position is measured after the frame.
  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0 || !inSheet || _checkQueued) return false;
    _checkQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkQueued = false;
      if (!mounted) return;
      final gone = _titleGone();
      if (gone != _titleAway) {
        _titleAway = gone;
        _publishHeader();
      }
    });
    return false;
  }

  void _ambient() {
    final pal = paletteOf(null, data.series.ambient);
    final notifier = ref.read(glassAmbientProvider.notifier);
    _amb = notifier;
    _prevAmbient = notifier.state;
    if (pal != null) notifier.state = GlassAmbientSpec.palette(pal, opacity: 0.28);
  }

  @override
  void dispose() {
    final reg = _shortcuts, t = _shortcutToken, prev = _prevAmbient;
    final amb = _amb, header = _header;
    Future.microtask(() {
      reg.unregister(t);
      try {
        header?.state = null;
      } catch (_) {}
      try {
        if (amb != null && prev != null) amb.state = prev;
      } catch (_) {}
    });
    chapters.dispose();
    ring.dispose();
    titleFocus.dispose();
    _own.dispose();
    leftTop.dispose();
    super.dispose();
  }

  void _wire() {
    final c = commands;
    c.continueReading = () => widget.variant.primary(context, this);
    c.readAll =
        data.chapters.length > 1 && !data.novel ? () => unawaited(enterReader(context, ref, Routes.readAll(data.sourceId, data.seriesKey), fromRect: Offset.zero & MediaQuery.sizeOf(context))) : null;
    c.toggleFollow = () => fire(logic.toggleFollow());
    c.favorite = () => fire(logic.favorite());
    c.notify = () => fire(logic.notify());
    c.downloadNext10 = () => fire(enqueueSeriesChapters(ref, data, next10Keys(ref, data)));
    c.pickChapter = focusGoTo;
    c.previouslyOn = () {
      if (ref.read(sourceSeriesProgressProvider(data.progressKey)).isNotEmpty) openPreviouslyOn(ref, data);
    };
    c.tags = () => openTagsSheet(context, data);
    c.share = () => copySeriesLink(ref, data);
    c.recommend = glassSheetRegistered('recommend') ? () => openRecommendSheet(ref, sourceId: data.sourceId, seriesKey: data.seriesKey, title: data.title) : null;
    c.toggleSort = () => setChapterOrder(ref, data, chapters, chapters.order == 'newest' ? 'oldest' : 'newest');
    c.select = toggleSelect;
    c.focusGoTo = focusGoTo;
    c.more = () => openMenu(rectOf(bandKey.currentContext ?? context));
  }

  void openMenu(Rect anchor) => unawaited(showSeriesMenu(context, ref, data, anchor));

  void toggleSelect() {
    final s = chapters.selection;
    if (s.isActive) {
      s.end();
    } else {
      s.begin();
    }
  }

  void focusGoTo() {
    chapters.goToFocus.requestFocus();
    final ctx = chapters.goToFocus.context;
    if (ctx != null) unawaited(Scrollable.ensureVisible(ctx, alignment: 0.2, duration: const Duration(milliseconds: 400)));
  }

  /// Scrolls to [key] and pulses its row.
  void jumpTo(String key) {
    final shown = shownChapters(data, chapters.order);
    final i = shown.indexWhere((c) => c.id == key);
    if (i < 0) return;
    chapters.pulse = key;
    chapters.ping();
    final scale = rowTextScale(context);
    // The book's contents build a 400-row window around the focus (glass 8.13), so the row's index is relative to it.
    final idx = data.novel ? i - tocWindow(shown.length, i).start : i;
    final ext = List<double>.filled(idx + 1, data.novel ? kTocRowExtent * scale : chapterRowExtent(hasSecondary: false, textScale: scale));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) scrollToRow(context, chapters, ext, idx);
    });
  }

  /// Esc: clear the selection, then end select mode, then close.
  bool escape() {
    final s = chapters.selection;
    if (s.isActive && s.count > 0) {
      s.clearSelection();
      return true;
    }
    if (s.isActive) {
      s.end();
      return true;
    }
    seriesBack(ref, sourceId: data.sourceId);
    return true;
  }

  void _openSheetParam() {
    switch (widget.sheet) {
      case 'tags':
        openTagsSheet(context, data);
      case 'move-source':
        if (data.isFollowed) openMoveSource(context, data);
      case 'image':
        openCover();
    }
  }

  /// The image viewer, zooming from the cover's rect (`?sheet=image`).
  void openCover() {
    final url = resolveCover(ref, data.series.coverUrl);
    if (url.isEmpty) return;
    final rect = rectOf(coverKey.currentContext ?? context);
    unawaited(Navigator.of(context, rootNavigator: true).push<void>(GlassImageViewerRoute<void>(image: NetworkImage(url, headers: apiImageHeadersOf(context)), thumbRect: rect, description: 'Cover of ${data.title}')));
  }

  /// Warm the Continue chapter's manifest once the sheet first settles.
  void warm(String? chapterKey) {
    if (_warmed) return;
    _warmed = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) warmContinue(ref, data, chapterKey);
    });
  }

  /// Downloads every unsaved chapter.
  void downloadSeries() => fire(enqueueSeriesChapters(ref, data, [for (final c in data.chapters) c.id]));

  Widget _below() => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if ((data.series.description ?? '').isNotEmpty) ...[
            SeriesDescription(text: data.series.description!),
            // "More" is a 44 px target under the text: the gap after it is smaller than after a description that has none.
            SizedBox(height: data.series.description!.length > 140 ? 8 : 16),
          ],
          if (layout == SeriesLayout.desktop) const SizedBox.shrink() else ...[OfficialLinks(data: data), const SizedBox(height: 12)],
          SeriesDownloadCard(data: data),
          const SizedBox(height: 8),
          SeriesCircleBlock(sourceId: data.sourceId, seriesKey: data.seriesKey, readingOrder: [for (final c in data.readingOrder) (key: c.id, number: c.number)], mature: widget.mature),
          const SizedBox(height: 8),
          PreviouslyOnRow(data: data),
          const SizedBox(height: 8),
          MoreLikeThisRail(sourceId: data.sourceId, seriesKey: data.seriesKey, title: data.title),
          const SizedBox(height: 8),
        ],
      );

  List<Widget> _chapterSlivers() => [
        PinnedHeaderSliver(child: ChaptersHeader(data: data, chapters: chapters, onSelect: toggleSelect)),
        if (data.chapters.length > 50) SliverToBoxAdapter(child: GoToField(data: data, chapters: chapters, onJump: jumpTo)),
        if (chapters.selection.isActive) SliverToBoxAdapter(child: SelectHelpers(data: data, chapters: chapters)),
        ...widget.variant.chapterSlivers(context, this),
        const SliverToBoxAdapter(child: SizedBox(height: 160)),
      ];

  @override
  Widget build(BuildContext context) {
    watchRun(ref, data, chapters);
    final size = MediaQuery.sizeOf(context);
    final l = layout;
    final margin = GlassFrame.screenMargin(context);
    // The phone sheet has its own header bar right above the page, so its band is only the soft start of the hero: just the room the
    // header block rises into plus [_sheetHeaderGap]. The wider layouts keep the 280 (240 on the desktop frame) band with the nav row.
    final sheet = inSheet;
    final bandH = sheet ? _headerLift + _sheetHeaderGap : (l == SeriesLayout.desktop ? 240.0 : 280.0);
    final route = ModalRoute.of(context);
    final leading = route is GlassSheetRoute || route is GlassFormRoute ? null : GlassBackChevron(onTap: () => seriesBack(ref, sourceId: data.followed == null ? data.sourceId : null));
    final inset = leading == null ? 0.0 : MediaQuery.paddingOf(context).top;
    // The backdrop is gone where the header block starts: 120 px down on the desktop frame (its left column), else where the lift ends.
    final fadeEnd = l == SeriesLayout.desktop ? 120.0 : bandH + inset - _headerLift;
    final band = GlassFollowRing(
      controller: ring,
      child: KeyedSubtree(key: bandKey, child: SeriesBand(data: data, height: bandH + inset, fadeEnd: fadeEnd, topInset: inset, leading: leading, actions: !sheet, onMore: openMenu)),
    );
    final offline = !isOnline(ref);

    Widget scroll;
    Widget? left;
    if (l == SeriesLayout.desktop) {
      final cols = math.min(960.0, size.width - (route is GlassFormRoute ? 48 : 0));
      final rightW = math.min(544.0, cols - 352 - 32);
      scroll = CustomScrollView(
        controller: _own,
        slivers: [
          SliverToBoxAdapter(child: band),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(352 + 32, 24, 32, 0),
            sliver: SliverConstrainedCrossAxis(maxExtent: rightW, sliver: SliverToBoxAdapter(child: _below())),
          ),
          SliverPadding(padding: const EdgeInsets.only(left: 352 + 16), sliver: SliverConstrainedCrossAxis(maxExtent: rightW + 32, sliver: SliverMainAxisGroup(slivers: _chapterSlivers()))),
        ],
      );
      left = ValueListenableBuilder<double>(
        valueListenable: leftTop,
        builder: (context, top, child) => Positioned(key: const ValueKey('series-left-column'), left: 32, top: top, width: 320, bottom: 24, child: child!),
        child: SingleChildScrollView(
          primary: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              widget.variant.header(context, this),
              const SizedBox(height: 16),
              OfficialLinks(data: data),
            ],
          ),
        ),
      );
    } else {
      scroll = CustomScrollView(
        controller: inSheet ? null : _own,
        slivers: [
          SliverToBoxAdapter(child: band),
          // The header rises 96 px onto the band's gradient and gives that room back to the layout (a translate left a dead band
          // above the chapters); the rest follows 16 px under it.
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: margin),
            sliver: SliverToBoxAdapter(child: SeriesLift(by: _headerLift, child: widget.variant.header(context, this))),
          ),
          SliverPadding(padding: EdgeInsets.fromLTRB(margin, 16, margin, 0), sliver: SliverToBoxAdapter(child: _below())),
          ..._chapterSlivers(),
        ],
      );
    }

    final count = data.chapters.length;
    if (count > 200 && !data.novel) {
      // ponytail: the phone sheet's scroll controller is the sheet's shared primary one, which the fast-scroll thumb cannot own;
      // the thumb shows on the full page and the windows only. Give the sheet its own controller hand-off if owners want it there.
      final ScrollController? ctl = inSheet ? null : _own;
      if (ctl != null) {
        final shown = shownChapters(data, chapters.order);
        scroll = GlassFastScroll(
          controller: ctl,
          itemCount: count,
          rowExtent: chapterRowExtent(hasSecondary: false, textScale: rowTextScale(context)),
          labelAt: (i) => chapterNum(shown[i.clamp(0, count - 1)].number) ?? '·',
          semanticsLabel: 'Chapter fast scroll',
          child: scroll,
        );
      }
    }

    if (sheet) scroll = NotificationListener<ScrollNotification>(onNotification: _onScroll, child: scroll);

    final page = SeriesKeys(
      commands: commands,
      onEscape: escape,
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          children: [
            Positioned.fill(child: scroll),
            if (left != null) left,
            if (offline) const Positioned(top: 12, left: 0, right: 0, child: Center(child: SeriesOfflineCapsule())),
            ChapterSelectToolbar(data: data, chapters: chapters),
          ],
        ),
      ),
    );
    if (l == SeriesLayout.phone) return page;
    // The tablet and desktop window: its nav row scrolls with the band and nothing floats above it, so focus has no top band; the
    // selection toolbar floats 24 px above the bottom, 52 tall (glass 8.12, 14.4).
    final banded = GlassFocusBandsScope(top: 0, bottom: chapters.selection.isActive ? 24 + 52 : 24, child: page);
    if (l != SeriesLayout.desktop || route is GlassFormRoute) return banded;
    return Align(alignment: Alignment.topCenter, child: SizedBox(width: math.min(960.0, size.width), child: banded));
  }
}

/// The back chevron of the full page (nothing beneath).
class GlassBackChevron extends StatelessWidget {
  const GlassBackChevron({super.key, required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) =>
      GlassIconButton(key: const ValueKey('series-back'), icon: GlassButtonIcon(GlassGlyph28.caretLeft.regular), label: 'Back', kind: GlassIconButtonKind.nav, onPressed: onTap);
}

/// The page's progress value, for the sheet's opening detent and the warm-up.
SeriesResume resumeFor(WidgetRef ref, GlassSeriesData d) => seriesResume(d.readingOrder, ref.watch(sourceSeriesProgressProvider(d.progressKey)), novel: d.novel);


/// Paints [child] [by] px higher and reports a height [by] px shorter, so what follows sits under where the child is drawn.
class SeriesLift extends SingleChildRenderObjectWidget {
  const SeriesLift({super.key, required this.by, required Widget super.child});
  final double by;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderLift(by);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) => (renderObject as _RenderLift).by = by;
}

class _RenderLift extends RenderProxyBox {
  _RenderLift(this._by);
  double _by;
  set by(double v) {
    if (v == _by) return;
    _by = v;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child!.layout(constraints.loosen().copyWith(minWidth: constraints.minWidth), parentUsesSize: true);
    size = constraints.constrain(Size(child!.size.width, math.max(0, child!.size.height - _by)));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child != null) context.paintChild(child!, offset + Offset(0, -_by));
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) => transform.translateByDouble(0, -_by, 0, 1);

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) => hitTestChildren(result, position: position);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      child != null && result.addWithPaintOffset(offset: Offset(0, -_by), position: position, hitTest: (r, p) => child!.hitTest(r, position: p));
}
