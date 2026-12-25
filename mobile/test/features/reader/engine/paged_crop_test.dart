import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/reader/engine/page_crop.dart';
import 'package:manhwamaniacs/features/reader/engine/page_turn.dart';
import 'package:manhwamaniacs/features/reader/engine/paged_reader_view.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_engine.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_engine_options.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_layout.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_page_image.dart';
import 'package:manhwamaniacs/features/reader/models/reader_chapter.dart';
import 'package:manhwamaniacs/features/reader/models/reader_page.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 800 x 1200 pages on a 400 x 800 screen: 400 x 600 whole.
ReaderChapter _chapter(String id) => ReaderChapter(
      id: id,
      seriesId: 's',
      sourceId: 'demo',
      title: 'Chapter',
      pageCount: 7,
      pages: [for (var n = 1; n <= 7; n++) ReaderPage(id: '$id-$n', number: n, imageUrl: 'http://example.test/$id/$n', width: 800, height: 1200)],
    );

Future<(ReaderEngine, ValueNotifier<bool>)> _pump(WidgetTester tester, String id, {bool crop = true, bool rtl = false, ReaderLayout layout = ReaderLayout.single}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  tester.view
    ..physicalSize = const Size(400, 800)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final engine = ReaderEngine();
  addTearDown(engine.dispose);
  final on = ValueNotifier(crop);
  final spec = ReaderLayoutSpec(layout: layout, rtl: rtl);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
      child: MaterialApp(
        home: ValueListenableBuilder(
          valueListenable: on,
          builder: (context, cropBorders, _) => PagedReaderView(
            controller: engine,
            chapter: _chapter(id),
            spec: spec,
            style: const PagedStageStyle(inset: 0),
            autoHideAfter: const Duration(days: 1),
            chromeBuilder: (context, state) => const SizedBox.shrink(),
            options: ReaderEngineOptions(
              cropBorders: cropBorders,
              pinch: true,
              pageOverlayBuilder: (context, page, chapter, size) => Stack(
                children: [
                  Positioned(left: 0.1 * size.width, top: 0.1 * size.height, width: 2, height: 2, child: SizedBox(key: Key('mark-$page'))),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return (engine, on);
}

void _turn(ReaderEngine e, int page) => e.turnTo(page, kind: PageTurn.cut, slideDuration: Duration.zero, slideCurve: Curves.linear, fadeDuration: Duration.zero);

void _know(String id, Map<int, PageBorders> pages) => pages.forEach((n, b) => pageBorderScans['http://example.test/$id/$n'] = b);

const _even = PageBorders(0.1, 0.1, 0.1, 0.1);

void main() {
  testWidgets('off is what it was: whole pages, no crop box', (tester) async {
    _know('off', {1: _even});
    await _pump(tester, 'off', crop: false);
    expect(find.byType(PageCropBox), findsNothing);
    expect(tester.getSize(find.byType(ReaderPageImage)), const Size(400, 600));
  });

  testWidgets('a page is cut on all four sides and what lies on it stays on its spot', (tester) async {
    _know('on', {1: const PageBorders(0.1, 0.1, 0.1, 0.2)});
    await _pump(tester, 'on');
    final box = tester.getRect(find.byType(PageCropBox)), page = tester.getRect(find.byType(ReaderPageImage));
    expect(box.width, closeTo(400, 0.01));
    expect(box.height, closeTo(525, 0.01));
    expect(page.width, closeTo(500, 0.01));
    expect(page.height, closeTo(750, 0.01));
    expect(box.center.dy, closeTo(400, 0.01));
    final mark = tester.getTopLeft(find.byKey(const Key('mark-1')));
    expect(mark.dx, closeTo(box.left, 0.01));
    expect(mark.dy, closeTo(box.top, 0.01));
  });

  testWidgets('switching on and off keeps the page and the zoom', (tester) async {
    _know('switch', {for (var n = 1; n <= 7; n++) n: _even});
    final (e, on) = await _pump(tester, 'switch', crop: false);
    _turn(e, 4);
    await tester.pump();
    e.zoomAt(const Offset(200, 400), 2, duration: Duration.zero, curve: Curves.linear);
    await tester.pump();
    await tester.pump();
    final zoom = e.value.zoom;
    expect(zoom, greaterThan(1));
    for (final crop in [true, false]) {
      on.value = crop;
      await tester.pump();
      await tester.pump();
      expect(find.byType(PageCropBox), crop ? findsOneWidget : findsNothing);
      expect(e.value.page, 4);
      expect(e.value.zoom, zoom);
    }
  });

  testWidgets('facing pages keep the inner edge and lose the same elsewhere, in both directions', (tester) async {
    _know('pair', {
      1: _even,
      2: const PageBorders(0.1, 0.05, 0.1, 0.1),
      3: const PageBorders(0.1, 0.1, 0.06, 0.02),
      4: _even,
      5: _even,
    });
    for (final rtl in [false, true]) {
      final (e, _) = await _pump(tester, 'pair', layout: ReaderLayout.double, rtl: rtl);
      _turn(e, 2);
      await tester.pump();
      final boxes = tester.widgetList<PageCropBox>(find.byType(PageCropBox)).toList();
      final outside = rtl ? 0.1 : 0.06;
      expect(boxes.first.crop, rectMoreOrLessEquals(Rect.fromLTRB(outside, 0.05, 1, 0.98), epsilon: 0.001), reason: 'rtl $rtl');
      expect(boxes.last.crop, rectMoreOrLessEquals(Rect.fromLTRB(0, 0.05, 1 - outside, 0.98), epsilon: 0.001), reason: 'rtl $rtl');
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a page waits for its borders, and so does the one facing it', (tester) async {
    _know('wait', {1: _even, 2: _even});
    final (e, _) = await _pump(tester, 'wait', layout: ReaderLayout.double);
    expect(tester.widget<ReaderPageImage>(find.byType(ReaderPageImage)).hold, isFalse);
    _turn(e, 2);
    await tester.pump();
    expect([for (final p in tester.widgetList<ReaderPageImage>(find.byType(ReaderPageImage))) p.hold], [true, true]);
  });
}
