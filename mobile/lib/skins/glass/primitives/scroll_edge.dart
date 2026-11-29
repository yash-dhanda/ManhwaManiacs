import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/skins/glass/prefs.dart';
import 'package:manhwamaniacs/skins/glass/primitives/common.dart';
import 'package:manhwamaniacs/skins/glass/primitives/scrim.dart';

enum GlassEdge { top, bottom }

/// True while any vertical scroll view moves faster than [kGlassFastScrollPx] per update (a fling). The soft edges drop their
/// backdrop blur then: their content changes every frame, the blur under the plateau is invisible at that speed, and two
/// full-width blur passes per frame are the cost of every scroll.
final ValueNotifier<bool> glassFastScroll = ValueNotifier(false);
const double kGlassFastScrollPx = 8;

/// Installed once at the Glass root: feeds [glassFastScroll] from every scroll notification below it.
class GlassFastScrollListener extends StatelessWidget {
  const GlassFastScrollListener({super.key, required this.child});
  final Widget child;

  static bool _on(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    if (n is ScrollUpdateNotification) {
      final fast = (n.scrollDelta ?? 0).abs() >= kGlassFastScrollPx;
      if (fast != glassFastScroll.value) glassFastScroll.value = fast;
    } else if (n is ScrollEndNotification && glassFastScroll.value) {
      glassFastScroll.value = false;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => NotificationListener<ScrollNotification>(onNotification: _on, child: child);
}

/// The soft scroll edge (glass 7.32, `edgeSoft`, owner revision 2026-11-29 over 2026-10-02): a tint, never a blur band. It holds
/// `dimEdgePlateau` (0.64) from the screen edge to just past the centre of its bar row ([plateau]: top safe-top + 32, wider frames
/// safe-top + 40; bottom safe-bottom + 64, wider frames 16), then eases out
/// to clear over [fade] px (a smoothstep, so there is no visible step where the hold ends). It never grows with a toast or the
/// accessory: those are glass surfaces of their own, each with its own `dimLegibility` floor. [opacity] follows how much content is
/// under it. Under Solid glass and Reduce Transparency it becomes the hard edge (`edgeHard`), as tall as the bar group.
class GlassScrollEdge extends ConsumerWidget {
  const GlassScrollEdge({super.key, required this.edge, required this.plateau, this.opacity = 1});
  final GlassEdge edge;
  final double plateau;
  final double opacity;

  /// The soft fade after the hold (token `dim.edgeFade`).
  static const double fade = 48;

  /// What the hard edge adds past [plateau]: the rest of the bar group under the glyph row.
  static const double hardExtra = 20;

  /// The number of eased stops of the fade.
  static const int _steps = 8;

  /// The black alpha of the soft edge [y] px from its screen edge (pure, so the footprint is a unit test).
  static double alphaAt(double y, {required double plateau, double peak = 0.64}) {
    if (y <= plateau) return peak;
    final t = ((y - plateau) / fade).clamp(0.0, 1.0);
    return peak * (1 - t * t * (3 - 2 * t));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final solidGlass = ref.watch(glassA11yProvider.select((a) => a.solid));
    if (opacity <= 0) return const SizedBox.shrink();
    final top = edge == GlassEdge.top;
    if (solidGlass) {
      return SizedBox(
        height: plateau + hardExtra,
        child: Opacity(
          opacity: opacity,
          child: DecoratedBox(
            key: const ValueKey('glass-edge-hard'),
            decoration: BoxDecoration(color: GlassColors.edgeHard, border: Border(top: top ? BorderSide.none : BorderSide(color: gt.colorSeparator, width: 0.5), bottom: top ? BorderSide(color: gt.colorSeparator, width: 0.5) : BorderSide.none)),
            child: const SizedBox.expand(),
          ),
        ),
      );
    }
    final total = plateau + fade;
    final peak = gt.dimEdgePlateau;
    final begin = top ? Alignment.topCenter : Alignment.bottomCenter;
    final end = top ? Alignment.bottomCenter : Alignment.topCenter;
    final stops = <double>[0, for (var i = 0; i <= _steps; i++) (plateau + fade * i / _steps) / total];
    final colors = <Color>[for (final s in stops) Color.fromRGBO(0, 0, 0, alphaAt(s * total, plateau: plateau, peak: peak))];
    return SizedBox(
      height: total,
      child: Opacity(
        opacity: opacity,
        child: GlassScrimMark(
          label: 'edgeSoft',
          child: DecoratedBox(
            key: const ValueKey('glass-edge-soft'),
            decoration: BoxDecoration(gradient: LinearGradient(begin: begin, end: end, colors: colors, stops: stops)),
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
  }
}

/// The hard edge (glass 7.32, `edgeHard`) under pinned section headers: `Color(0xEB000000)` with a 0.5 px `separator`
/// line.
class GlassHardEdge extends StatelessWidget {
  const GlassHardEdge({super.key, required this.height, this.child});
  final double height;
  final Widget? child;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: height,
        child: DecoratedBox(
          decoration: BoxDecoration(color: GlassColors.edgeHard, border: Border(bottom: BorderSide(color: gt.colorSeparator, width: 0.5))),
          child: child,
        ),
      );
}

/// A scroll view with its soft edges: their opacity follows how much content is under them, from the nearest
/// `ScrollNotification`s (top `clamp(pixels / 24, 0, 1)`, bottom `clamp(extentAfter / 24, 0, 1)`).
class GlassScrollEdges extends StatefulWidget {
  const GlassScrollEdges({super.key, required this.child, required this.topPlateau, required this.bottomPlateau, this.showTop = true, this.showBottom = true});
  final Widget child;
  final double topPlateau;
  final double bottomPlateau;
  final bool showTop;
  final bool showBottom;

  @override
  State<GlassScrollEdges> createState() => _GlassScrollEdgesState();
}

class _GlassScrollEdgesState extends State<GlassScrollEdges> {
  double _top = 0;
  double _bottom = 1;

  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0) return false;
    final m = n.metrics;
    final top = (m.pixels / 24).clamp(0.0, 1.0);
    final bottom = (m.extentAfter / 24).clamp(0.0, 1.0);
    if (top != _top || bottom != _bottom) {
      setState(() {
      _top = top;
      _bottom = bottom;
    });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: Stack(
          children: [
            Positioned.fill(child: widget.child),
            if (widget.showTop) Positioned(left: 0, right: 0, top: 0, child: IgnorePointer(child: GlassScrollEdge(edge: GlassEdge.top, plateau: widget.topPlateau, opacity: _top))),
            if (widget.showBottom) Positioned(left: 0, right: 0, bottom: 0, child: IgnorePointer(child: GlassScrollEdge(edge: GlassEdge.bottom, plateau: widget.bottomPlateau, opacity: _bottom))),
          ],
        ),
      );
}
