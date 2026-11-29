import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/core/network/api_image.dart';
import 'package:manhwamaniacs/features/discover_for_me/deck/discover_labels.dart';
import 'package:manhwamaniacs/features/discover_for_me/deck/swipe_deck.dart';
import 'package:manhwamaniacs/features/library/models/world_item.dart';
import 'package:manhwamaniacs/features/settings/providers/settings_provider.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';
import 'package:manhwamaniacs/skins/cinematic/duotone.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_badge.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_image.dart';
import 'package:manhwamaniacs/skins/cinematic/tokens.g.dart';
import 'package:manhwamaniacs/skins/cinematic/type.dart';

/// The rubber stamp that fades in as a card nears its threshold: a ruled box in the verdict's
/// colour on a black wash, set in the headline role. `proof` is the pass, `set` the start and `info` the read.
class CineDeckStamp extends StatelessWidget {
  const CineDeckStamp({super.key, required this.direction});
  final SwipeDirection direction;

  @override
  Widget build(BuildContext context) {
    final c = context.cine;
    final color = switch (direction) {
      SwipeDirection.left => c.colorProof,
      SwipeDirection.right => c.colorSet,
      SwipeDirection.up => c.colorInfo,
    };
    return Container(
      padding: EdgeInsets.symmetric(horizontal: c.space3, vertical: c.space1),
      decoration: BoxDecoration(color: c.colorPaper0.withValues(alpha: 0.6), border: Border.all(color: color, width: 3)),
      child: CineRoleText(kStampWords[direction]!, c.typeHeadline, color: color),
    );
  }
}

/// One title on the deck (cinematic 9.1.3): the cover full bleed, its foot darkened, and a short
/// editorial caption set on it: kicker, title, the stats credit, the `why` as a pull quote with the
/// `spot` rule, the genres and tags as text badges, and where it can be read. A title none of the
/// reader's sources carry has the duotone cover every information-only card of the app has.
class CineDeckCard extends ConsumerWidget {
  const CineDeckCard({super.key, required this.item, required this.top});
  final WorldItem item;

  /// The card being judged, not one waiting behind it: only it speaks to a screen reader.
  final bool top;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.cine;
    final gate = ref.watch(matureContentProvider).valueOrNull ?? false;
    final base = ref.watch(apiBaseUrlProvider);
    final cover = item.coverUrl == null ? null : resolveApiResourceUrl(base, item.coverUrl!);
    final onSources = item.available.isNotEmpty;
    Widget art = CineImage(url: cover, title: item.title, withCredentials: false);
    if (!onSources) art = CineDuotone(duo: item.ambient?.duo ?? c.colorAmbientFallbackDuo, child: art);
    final kind = kindLine(item).toUpperCase();
    final stats = statsLine(item);
    final chips = chipsOf(item);

    final card = Container(
      key: ValueKey('deck-card-${item.anilistId}'),
      decoration: BoxDecoration(color: c.colorPaper1, border: Border.all(color: c.colorHairlineArt)),
      child: Stack(fit: StackFit.expand, children: [
        art,
        Positioned.fill(child: DecoratedBox(decoration: BoxDecoration(gradient: c.scrimFootBlack))),
        if (item.isAdult && gate) Positioned(left: c.space3, top: c.space3, child: CineBadge.certificate(onArt: true)),
        Positioned(
          left: c.space4,
          right: c.space4,
          bottom: c.space4,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            if (kind.isNotEmpty) CineRoleText(kind, c.typeKicker, color: c.colorInk80, maxLines: 1, overflow: TextOverflow.ellipsis),
            SizedBox(height: c.space1),
            CineRoleText(item.title, c.typeHeadline, maxLines: 2, overflow: TextOverflow.ellipsis),
            if (stats.isNotEmpty) ...[SizedBox(height: c.space1), CineRoleText(stats, c.typeCredit, color: c.colorInk80, maxLines: 1)],
            if (item.why != null) ...[
              SizedBox(height: c.space2),
              Container(
                padding: const EdgeInsets.only(left: 10),
                decoration: BoxDecoration(border: Border(left: BorderSide(color: c.colorSpot, width: 2))),
                child: CineRoleText(item.why!, c.typeBodyItalic, color: c.colorInk80, maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
            ],
            if (chips.isNotEmpty) ...[
              SizedBox(height: c.space2),
              Wrap(spacing: c.space1, runSpacing: c.space1, children: [for (final chip in chips) CineBadge(chip.toUpperCase(), variant: CineBadgeVariant.text, onArt: true)]),
            ],
            SizedBox(height: c.space2),
            CineRoleText(
              availabilityLine(item).toUpperCase(),
              c.typeCredit,
              color: onSources ? c.colorSet : c.colorInk60,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],),
        ),
      ],),
    );
    return top ? Semantics(label: cardLabel(item), excludeSemantics: true, child: card) : ExcludeSemantics(child: card);
  }
}
