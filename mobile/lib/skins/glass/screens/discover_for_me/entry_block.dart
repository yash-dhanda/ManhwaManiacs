import 'package:flutter/widgets.dart';
import 'package:manhwamaniacs/skins/glass/primitives/cards/slab.dart';
import 'package:manhwamaniacs/skins/glass/primitives/common.dart';
import 'package:manhwamaniacs/skins/glass/primitives/glyphs.dart';
import 'package:manhwamaniacs/skins/glass/primitives/glyphs_more.dart';

/// The way into Discover for me from For you and from Search's idle state: one slab, the sparkle
/// in the `machine` light the skin gives everything picked for you, and a line on what it is.
class GlassDiscoverForMeEntry extends StatelessWidget {
  const GlassDiscoverForMeEntry({super.key, required this.onOpen});
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => GlassSlab(
        key: const ValueKey('discover-for-me-entry'),
        onTap: onOpen,
        padding: const EdgeInsets.all(16),
        semanticsLabel: 'Discover for me. Swipe through titles picked for you.',
        child: Row(children: [
          Icon(GlassGlyph.sparkle.fill, size: 26, color: gt.colorMachine),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              GlassLabel('Discover for me', role: gt.typeHeadline, maxLines: 2),
              GlassLabel('Swipe through titles picked for you', role: gt.typeFootnote, color: gt.colorLabel2, maxLines: 2),
            ],),
          ),
          Icon(GlassGlyph28.arrowRight.regular, size: 18, color: gt.colorLabel3),
        ],),
      );
}
