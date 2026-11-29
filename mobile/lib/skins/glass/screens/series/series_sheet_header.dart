import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/skins/contract.g.dart';
import 'package:manhwamaniacs/skins/glass/prefs.dart';
import 'package:manhwamaniacs/skins/glass/primitives/common.dart' show gt;
import 'package:manhwamaniacs/skins/glass/primitives/glass_button.dart' show GlassButtonIcon;
import 'package:manhwamaniacs/skins/glass/primitives/glass_group.dart';
import 'package:manhwamaniacs/skins/glass/primitives/glyphs.dart';
import 'package:manhwamaniacs/skins/glass/routes/glass_sheet_route.dart' show GlassSheetRoute;
import 'package:manhwamaniacs/skins/glass/screens/series/series_actions.dart' show showSeriesMenu;
import 'package:manhwamaniacs/skins/glass/screens/series/series_data.dart';
import 'package:manhwamaniacs/skins/glass/screens/series/series_header.dart' show copySeriesLink, rectOf;
import 'package:manhwamaniacs/skins/glass/type.dart' show GlassText;
import 'package:manhwamaniacs/skins/skins.dart';

/// What the series page tells its sheet's own header: the series (for the actions) and whether the big title has scrolled out of
/// view (so the header names the series instead of "Series").
typedef SeriesSheetHeader = ({GlassSeriesData data, bool titleScrolledAway});

/// The page publishes here, keyed by its sheet route, and the sheet's header (built by the route, a sibling of the page, so it cannot
/// read the page's state) listens. A series opened over another series has its own route and so its own entry.
final seriesSheetHeaderProvider = StateProvider.family<SeriesSheetHeader?, Object?>((ref, route) => null);

/// Share, the series' bookmarks and the ⋯ menu, in the trailing slot of the sheet's header (before the close button), so the sheet
/// has one header and its actions are drawn once. Nothing outside a phone sheet (the wider windows keep them in the band).
class SeriesSheetActions extends ConsumerWidget {
  const SeriesSheetActions({super.key});

  /// The capsule's width: three 44 px cells, no gap. The header's title gets what is left of the row.
  static const double width = 3 * 44;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final route = ModalRoute.of(context);
    if (route is! GlassSheetRoute) return const SizedBox.shrink();
    final d = ref.watch(seriesSheetHeaderProvider(route).select((h) => h?.data));
    if (d == null) return const SizedBox.shrink();
    return Builder(
      builder: (c) => GlassGroup(
        key: const ValueKey('series-sheet-actions'),
        gap: 0,
        items: [
          GlassGroupItem(icon: GlassButtonIcon(GlassGlyph.arrowSquareOut.regular), label: 'Share', onPressed: () => copySeriesLink(ref, d)),
          GlassGroupItem(
            icon: GlassButtonIcon(GlassGlyph.bookmarkSimple.regular),
            label: 'Bookmarks for this series',
            onPressed: () => unawaited(ref.read(skinRouterProvider).push<void>(Routes.bookmarks({'source': d.sourceId, 'series': d.seriesKey}))),
          ),
          GlassGroupItem(icon: GlassButtonIcon(GlassGlyph.dotsThree.regular), label: 'More', onPressed: () => unawaited(showSeriesMenu(c, ref, d, rectOf(c)))),
        ],
      ),
    );
  }
}

/// The sheet header's title slot: "Series" while the page's big title is on screen, the series' own title (one line, ellipsized
/// before the actions) once it has scrolled away.
class SeriesSheetTitle extends ConsumerWidget {
  const SeriesSheetTitle({super.key, required this.fallback});

  /// The standard title widget ("Series").
  final Widget fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final route = ModalRoute.of(context);
    final h = route is GlassSheetRoute ? ref.watch(seriesSheetHeaderProvider(route)) : null;
    final compact = h != null && h.titleScrolledAway;
    final reduced = ref.watch(glassMotionPrefsProvider.select((m) => m.reduced));
    return AnimatedSwitcher(
      duration: reduced ? Duration.zero : const Duration(milliseconds: 150),
      layoutBuilder: (current, previous) => Stack(alignment: Alignment.centerLeft, children: [...previous, if (current != null) current]),
      child: compact
          ? Semantics(
              key: const ValueKey('series-sheet-title'),
              header: true,
              child: GlassText(h.data.title, role: gt.typeTitle2, onGlass: true, maxLines: 1, overflow: TextOverflow.ellipsis, maxScale: 1.5),
            )
          : KeyedSubtree(key: const ValueKey('series-sheet-title-plain'), child: fallback),
    );
  }
}
