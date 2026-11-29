import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/core/network/api_image.dart';
import 'package:manhwamaniacs/features/discover_for_me/deck/discover_labels.dart';
import 'package:manhwamaniacs/features/discover_for_me/deck/swipe_deck.dart';
import 'package:manhwamaniacs/features/library/models/world_item.dart';
import 'package:manhwamaniacs/features/settings/providers/settings_provider.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';
import 'package:manhwamaniacs/skins/glass/primitives/badge.dart';
import 'package:manhwamaniacs/skins/glass/primitives/chip.dart';
import 'package:manhwamaniacs/skins/glass/primitives/common.dart';
import 'package:manhwamaniacs/skins/glass/primitives/poster.dart';

/// The stamp that fades in as a card nears its threshold: a rimmed capsule in the verdict's colour
/// over a dark wash. `danger` is the pass, `success` the start and `info` the read.
class GlassDeckStamp extends StatelessWidget {
  const GlassDeckStamp({super.key, required this.direction});
  final SwipeDirection direction;

  @override
  Widget build(BuildContext context) {
    final color = switch (direction) {
      SwipeDirection.left => gt.colorDanger,
      SwipeDirection.right => gt.colorSuccess,
      SwipeDirection.up => gt.colorInfo,
    };
    return DecoratedBox(
      decoration: BoxDecoration(color: gt.colorSurface1.withValues(alpha: 0.85), borderRadius: BorderRadius.circular(16), border: Border.all(color: color, width: 3)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: GlassLabel(kStampWords[direction]!, role: gt.typeTitle2, color: color, wght: 800, extraTrackingEm: 0.08),
      ),
    );
  }
}

/// One title on the deck (glass 9.1.2): a rounded slab with the cover inset above its caption (title,
/// "Manhwa · Korea · Ongoing", the stats in mono, genres and tags as chips, the `why` line in italic)
/// and, last, where it can be read. The cover takes whatever height the caption leaves, so the card
/// fits any screen.
class GlassDeckCard extends ConsumerWidget {
  const GlassDeckCard({super.key, required this.item, required this.top});
  final WorldItem item;

  /// The card being judged, not one waiting behind it: only it speaks to a screen reader.
  final bool top;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final gate = ref.watch(matureContentProvider).valueOrNull ?? false;
    final base = ref.watch(apiBaseUrlProvider);
    final url = item.coverUrl == null ? null : resolveApiResourceUrl(base, item.coverUrl!);
    final onSources = item.available.isNotEmpty;
    final kind = kindLine(item);
    final stats = statsLine(item);
    final chips = chipsOf(item, max: 4);

    final card = DecoratedBox(
      key: ValueKey('deck-card-${item.anilistId}'),
      decoration: BoxDecoration(color: gt.colorSurface1, borderRadius: BorderRadius.circular(28), border: Border.all(color: gt.colorSeparator)),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: Stack(fit: StackFit.expand, children: [
                if (url == null) ColoredBox(color: gt.colorSurface2) else GlassCoverImage(url: url, withCredentials: false),
                if (item.isAdult && gate) const Positioned(left: 8, top: 8, child: GlassBadge.mature(onCover: true)),
              ],),
            ),
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              GlassLabel(item.title, role: gt.typeTitle3, maxLines: 2),
              if (kind.isNotEmpty) GlassLabel(kind, role: gt.typeCaption1, color: gt.colorLabel3),
              if (stats.isNotEmpty) GlassLabel(stats, role: gt.typeMono, size: 13, height: 16, color: gt.colorLabel2),
              if (chips.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Wrap(spacing: 4, runSpacing: 4, children: [for (final chip in chips) GlassChip(label: chip, kind: GlassChipKind.tag)]),
                ),
              if (item.why != null)
                Padding(padding: const EdgeInsets.only(top: 6), child: GlassLabel(item.why!, role: gt.typeFootnote, italic: true, color: gt.colorLabel2, maxLines: 2)),
              Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 2),
                child: GlassLabel(availabilityLine(item), role: gt.typeCaption1, wght: 600, color: onSources ? gt.colorSuccess : gt.colorLabel3),
              ),
            ],),
          ),
        ],),
      ),
    );
    return top ? Semantics(label: cardLabel(item), excludeSemantics: true, child: card) : ExcludeSemantics(child: card);
  }
}
