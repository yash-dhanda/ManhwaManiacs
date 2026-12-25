import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/reader/engine/page_crop.dart';
import 'package:manhwamaniacs/features/reader/engine/paged_reader_view.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_engine_view.dart';
import 'package:manhwamaniacs/features/reader/providers/reader_prefs_provider.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_switch.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/reader/guided_view.dart';

import '../../../screenshots/support/shot_network.dart';
import 'reader_paged_test.dart' show seedLayout;
import 'reader_setup_test.dart' show container, openSetup, texts;
import 'reader_test_support.dart';

void _know() {
  for (final p in readerChapter('c2').pages) {
    pageBorderScans[pageCropKey(p)] = const PageBorders(0.1, 0.1, 0.1, 0.1);
  }
}

void main() {
  setUpAll(setUpShotCoverCache);

  for (final origin in [ReaderRigOrigin.manifest, ReaderRigOrigin.source]) {
    testWidgets('the switch in the setup sheet crops the page under it, from ${origin.name}', (tester) async {
      _know();
      await pumpReader(tester, origin: origin);
      await settleReader(tester, ms: 500);
      expect(find.byType(PageCropBox), findsNothing, reason: 'off by default');
      await openSetup(tester);
      expect(texts(tester), contains('Crop page borders'));
      final row = find.byWidgetPredicate((w) => w is CineSwitch && w.label == 'Crop page borders');
      await tester.ensureVisible(row);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(row);
      await settleReader(tester, ms: 600);
      expect(container(tester).read(readerPrefsProvider('demo:k')).cropBorders, isTrue);
      final engine = tester.widget<ReaderEngineView>(find.byType(ReaderEngineView)).controller;
      expect(engine.pageToViewport(1, 0.1, 0).dx, closeTo(0, 0.01));
      expect(engine.value.page, 1);
      await disposeReader(tester);
    });
  }

  testWidgets('it reaches the paged layout', (tester) async {
    _know();
    await pumpReader(tester, prefsValues: seedLayout('single', more: {'cropBorders': true}));
    await settleReader(tester, ms: 500);
    expect(tester.widget<PagedReaderView>(find.byType(PagedReaderView)).options.cropBorders, isTrue);
    expect(tester.widget<PageCropBox>(find.byType(PageCropBox).first).crop.left, 0.1);
    await disposeReader(tester);
  });

  testWidgets('it reaches guided view, where page fractions still land on the drawing', (tester) async {
    _know();
    await pumpReader(tester, prefsValues: seedLayout('guided', more: {'cropBorders': true}));
    await settleReader(tester, ms: 500);
    final camera = tester.widget<CineGuidedView>(find.byType(CineGuidedView)).engine.camera;
    final full = Offset.zero & camera.viewport;
    final left = camera.pageRectPx(1);
    // 800 x 2400 pages: the height decides, so the cut top and bottom sit on the screen's edges.
    expect(left.top + 0.1 * left.height, closeTo(full.top, 0.01));
    expect(left.bottom - 0.1 * left.height, closeTo(full.bottom, 0.01));
    await disposeReader(tester);
  });
}
