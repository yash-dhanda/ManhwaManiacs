import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/skins/glass/frame.dart';
import 'package:manhwamaniacs/skins/glass/shell/shell_providers.dart';

/// Scroll insets of Glass content (glass 2.2). Pure so the numbers are unit tests.
@immutable
class GlassInsets {
  const GlassInsets({required this.top, required this.bottom});
  final double top;
  final double bottom;

  static GlassInsets compute({
    required GlassFrameKind frame,
    required EdgeInsets safe,
    required double keyboard,
    required bool accessory,
  }) {
    final phone = frame == GlassFrameKind.phone;
    // Wider frames clear the status bar too (an iPad's 24 px).
    final top = phone ? safe.top + 60 : safe.top + 76;
    double bottom = phone ? safe.bottom + 85 + (accessory ? 56 : 0) : 24;
    if (keyboard > 0) bottom = safe.bottom + 16;
    return GlassInsets(top: top, bottom: bottom);
  }

  /// The hold of the top `GlassScrollEdge`: the status bar and the nav row's centre line, safe-top + 32 (the row is 44 tall at
  /// safe-top + 8), safe-top + 40 on wider frames (the 48 px toolbar row at safe-top + 12). The 48 px fade that follows still carries
  /// >= 0.55 where the glyphs end (11 px on), which keeps bar labels at >= 4.5:1 over white. A toast or capsule never lengthens it: each
  /// is a glass surface with its own dim.
  static double topPlateau({required GlassFrameKind frame, required double safeTop}) => frame == GlassFrameKind.phone ? safeTop + 32 : safeTop + 40;

  /// The hold of the bottom edge: the home indicator and the dock's glyph row up to its upper third, safe-bottom + 64 (the dock is 64
  /// tall at safe-bottom + 21; its glyphs end 9 px past the hold, still >= 0.55). Wider frames carry no dock, only a 16 px hold
  /// under the floating accessory. The accessory never lengthens it.
  static double bottomPlateau({required GlassFrameKind frame, required double safeBottom}) => frame == GlassFrameKind.phone ? safeBottom + 64 : 16;

  static GlassInsets of(BuildContext context, {bool accessory = false}) => compute(
        frame: GlassFrame.of(context),
        safe: MediaQuery.paddingOf(context),
        keyboard: MediaQuery.viewInsetsOf(context).bottom,
        accessory: accessory,
      );

  /// Reads the accessory state from the providers.
  static GlassInsets watch(BuildContext context, WidgetRef ref) =>
      of(context, accessory: ref.watch(glassAccessoryVisibleProvider));
}
