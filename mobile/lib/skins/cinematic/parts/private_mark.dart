import 'package:flutter/material.dart';
import 'package:manhwamaniacs/skins/cinematic/tokens.g.dart';
import 'package:manhwamaniacs/skins/cinematic/type.dart';

/// The most width the mark takes in a reader's bar, its gap included.
const double kPrivateMarkWidth = 72;

/// `PRIVATE` in a reader's bar while private reading is on. It shrinks at a large text size
/// instead of pushing the buttons beside it out of the bar.
class PrivateMark extends StatelessWidget {
  const PrivateMark({super.key, required this.ground, required this.ink});
  final Color ground, ink;

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Private reading is on',
        excludeSemantics: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: kPrivateMarkWidth - 8),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              decoration: BoxDecoration(color: ground, border: Border.all(color: ink)),
              child: CineRoleText('PRIVATE', context.cine.typeMicro, color: ink, maxLines: 1),
            ),
          ),
        ),
      );
}
