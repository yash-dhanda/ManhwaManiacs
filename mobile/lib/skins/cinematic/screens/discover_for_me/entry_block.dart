import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_button.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/glyphs.dart';
import 'package:manhwamaniacs/skins/cinematic/tokens.g.dart';
import 'package:manhwamaniacs/skins/cinematic/type.dart';
import 'package:manhwamaniacs/skins/discover_for_me_route.dart';

/// The way into Discover for me from Picks and from Discover's idle page: a plate with a `spot`
/// rule on its edge, set like a magazine's "in this issue" call-out.
class CineDiscoverForMeEntry extends StatelessWidget {
  const CineDiscoverForMeEntry({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.cine;
    return Container(
      key: const Key('discover-for-me-entry'),
      decoration: BoxDecoration(color: c.colorPaper1, border: Border(left: BorderSide(color: c.colorSpot, width: 2))),
      padding: EdgeInsets.all(c.space4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CineRoleText('NEW · DISCOVER FOR ME', c.typeKicker, color: c.colorSpot),
        SizedBox(height: c.space2),
        CineRoleText('Swipe your way to the next read.', c.typeSubhead),
        SizedBox(height: c.space2),
        CineRoleText('An endless deck of titles picked for you. Left to pass, right to start reading, up if you have read it already.', c.typeCaption, color: c.colorInk60),
        SizedBox(height: c.space4),
        CineButton(label: 'Open the deck', leadingGlyph: CineGlyph.sparkle, onPressed: () => context.push(kDiscoverForMePath)),
      ],),
    );
  }
}
