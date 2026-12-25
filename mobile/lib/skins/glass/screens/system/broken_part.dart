import 'package:flutter/widgets.dart';
import 'package:manhwamaniacs/skins/glass/primitives/common.dart';
import 'package:manhwamaniacs/skins/glass/screens/system/route_error.dart';
import 'package:manhwamaniacs/skins/glass/type.dart';

/// What stays where a widget kept failing to build. Only a slot big enough to be a page gets the page-sized notice; a row or
/// a card gets one quiet line, since the rest of the screen still works.
class GlassBrokenPart extends StatelessWidget {
  const GlassBrokenPart({super.key, required this.error, required this.onRetry});

  static const String line = "This part didn't load. Tap to try again.";

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) {
          if (box.hasBoundedHeight && box.maxHeight >= 480 && box.maxWidth >= 300) {
            return GlassRouteError(error: error, onRetry: onRetry);
          }
          return Semantics(
            button: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onRetry,
              child: Container(
                width: box.maxWidth.isFinite ? box.maxWidth : 240,
                constraints: const BoxConstraints(minHeight: 48),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(color: gt.colorFill3, borderRadius: BorderRadius.circular(12)),
                child: GlassText(line, role: gt.typeFootnote, color: gt.colorLabel2, textAlign: TextAlign.center),
              ),
            ),
          );
        },
      );
}
