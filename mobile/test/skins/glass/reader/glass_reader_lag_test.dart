import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/skins/glass/primitives/scrub_rail.dart';
import 'package:manhwamaniacs/skins/glass/screens/reader/glass_manga_reader.dart';
import 'package:manhwamaniacs/skins/glass/shell/glass_back_button.dart';

import 'glass_reader_rig.dart';

// Reading must not pay for chrome nobody sees: with the menu hidden the rail, the top groups and the soft edges are not mounted, so
// none of their glass, tickers or per-frame rebuilds run while the strip scrolls; they mount again the moment the menu is asked for.

GlassMangaReaderState _s(WidgetTester t) => t.state<GlassMangaReaderState>(find.byType(GlassMangaReader));

Future<void> _after(WidgetTester t, int ms) async {
  for (var e = 0; e < ms; e += 100) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('hidden, the menu mounts no scrub rail or top group; asking for it mounts them again', (t) async {
    await pumpGlassReader(t);
    await _after(t, 5600); // the menu shown at open idles out
    expect(_s(t).engine.value.chromeVisible, isFalse);
    expect(find.byType(GlassScrubRail), findsNothing);
    expect(find.byType(GlassBackButton), findsNothing);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 350)));
    await t.tapAt(const Offset(195, 420));
    await t.pump();
    expect(_s(t).engine.value.chromeVisible, isTrue);
    expect(find.byType(GlassScrubRail), findsOneWidget);
    await _after(t, 600);
    expect(find.byType(GlassBackButton), findsOneWidget);
    await disposeGlassReader(t);
  });

  testWidgets('shown at open, the rail is there; once the menu has idled out and dematerialised it is not', (t) async {
    await pumpGlassReader(t);
    await _after(t, 1000);
    expect(find.byType(GlassScrubRail), findsOneWidget);
    await _after(t, 5000);
    expect(find.byType(GlassScrubRail), findsNothing);
    await disposeGlassReader(t);
  });
}
