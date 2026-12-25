import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/reader/engine/page_crop.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_engine.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_engine_options.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_engine_view.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_page_image.dart';
import 'package:manhwamaniacs/features/reader/engine/reader_surface_slots.dart';
import 'package:manhwamaniacs/features/reader/models/reader_chapter.dart';
import 'package:manhwamaniacs/features/reader/models/reader_feed.dart';
import 'package:manhwamaniacs/features/reader/models/reader_page.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 390 px wide, so 1170 px tall whole and 1462.5 px with a tenth off each side.
ReaderChapter _chapter(String id, {String? folder}) => ReaderChapter(
      id: id,
      seriesId: 's',
      title: 'Chapter $id',
      pageCount: 8,
      pages: [for (var n = 1; n <= 8; n++) ReaderPage(id: '$id-$n', number: n, imageUrl: 'http://example.test/$id/$n', width: 800, height: 2400, localFile: folder == null ? null : File('$folder/$n.webp'))],
    );

const _slots = ReaderSurfaceSlots(chapterSeam: _seam, brokenPage: _broken, pagedCornerRadius: 0);
Widget _seam(BuildContext c, ReaderChapter ch, Axis a) => const SizedBox();
Widget _broken(BuildContext c, VoidCallback retry) => const SizedBox();

void _know(String id, {PageBorders borders = const PageBorders(0.1, 0.05, 0.1, 0.05), Iterable<int>? pages}) {
  for (final n in pages ?? [for (var n = 1; n <= 8; n++) n]) {
    pageBorderScans['http://example.test/$id/$n'] = borders;
  }
}

class _Rig {
  final ReaderEngine engine = ReaderEngine();
  final ValueNotifier<bool> crop = ValueNotifier(false);
  late final ValueNotifier<ReaderFeed> feed;
  late SharedPreferences prefs;
}

Future<_Rig> _pump(WidgetTester tester, {required String id, bool crop = false, String? folder, int page = 1, Map<String, Object> stored = const {}}) async {
  tester.view
    ..physicalSize = const Size(390, 844)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues(stored);
  final rig = _Rig()
    ..prefs = await SharedPreferences.getInstance()
    ..feed = ValueNotifier(ReaderFeed.of([_chapter(id, folder: folder)]))
    ..crop.value = crop;
  addTearDown(rig.engine.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [sharedPrefsProvider.overrideWithValue(rig.prefs)],
      child: MaterialApp(
        home: ListenableBuilder(
          listenable: Listenable.merge([rig.crop, rig.feed]),
          builder: (context, _) => ReaderEngineView(
            controller: rig.engine,
            slots: _slots,
            autoHideAfter: const Duration(seconds: 30),
            chromeBuilder: (context, state) => const SizedBox.shrink(),
            feed: rig.feed.value,
            initialPage: page,
            scrollStorageKey: 'k',
            onBack: () {},
            onOpenSeries: () {},
            options: ReaderEngineOptions(cropBorders: rig.crop.value),
          ),
        ),
      ),
    ),
  );
  await _settle(tester);
  return rig;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump();
  }
}

Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 5));
}

ScrollPosition _position(WidgetTester tester) => tester.state<ScrollableState>(find.byType(Scrollable).first).position;

/// Which part of [page] sits on the top edge of the screen.
double _atTop(_Rig r, int page) {
  final top = r.engine.pageToViewport(page, 0.5, 0).dy, bottom = r.engine.pageToViewport(page, 0.5, 1).dy;
  return -top / (bottom - top);
}

void main() {
  testWidgets('off is what it was: no crop box, whole pages, nothing scanned', (tester) async {
    _know('off');
    final r = await _pump(tester, id: 'off');
    expect(find.byType(PageCropBox), findsNothing);
    expect(r.engine.pageToViewport(1, 0, 0).dx, 0);
    expect(r.engine.pageToViewport(2, 0, 0).dy - r.engine.pageToViewport(1, 0, 0).dy, closeTo(1170, 0.01));
    await _finish(tester);
  });

  testWidgets('on: the drawing fills the width, pages stay flush, the page counter follows', (tester) async {
    _know('on');
    final r = await _pump(tester, id: 'on', crop: true);
    expect(r.engine.pageToViewport(1, 0.1, 0).dx, closeTo(0, 0.01));
    expect(r.engine.pageToViewport(1, 0.9, 0).dx, closeTo(390, 0.01));
    expect(r.engine.pageToViewport(2, 0.1, 0).dy - r.engine.pageToViewport(1, 0.1, 0).dy, closeTo(1462.5, 0.01), reason: 'top and bottom stay');
    final image = tester.getRect(find.byType(ReaderPageImage).first);
    expect(image.width, closeTo(487.5, 0.01));
    expect(image.left, closeTo(-48.75, 0.01));
    r.engine.seekToPage(5);
    await _settle(tester);
    expect(r.engine.value.page, 5);
    expect(_atTop(r, 5), closeTo(0, 0.001));
    await _finish(tester);
  });

  testWidgets('switching while reading keeps the spot, there and back', (tester) async {
    _know('switch');
    final r = await _pump(tester, id: 'switch', page: 4);
    _position(tester).jumpTo(_position(tester).pixels + 500);
    await _settle(tester);
    final before = _position(tester).pixels, spot = _atTop(r, 4);
    r.crop.value = true;
    await _settle(tester);
    expect(r.engine.pageToViewport(4, 0.1, 0).dx, closeTo(0, 0.01));
    expect(_atTop(r, 4), closeTo(spot, 0.001));
    expect(r.engine.value.page, 4);
    r.crop.value = false;
    await _settle(tester);
    expect(_position(tester).pixels, closeTo(before, 0.01));
    expect(_atTop(r, 4), closeTo(spot, 0.001));
    await _finish(tester);
  });

  testWidgets('the saved place means the same with the switch on or off', (tester) async {
    _know('resume');
    var r = await _pump(tester, id: 'resume', crop: true);
    r.engine.seekToPage(4);
    await _settle(tester);
    _position(tester).jumpTo(_position(tester).pixels + 600);
    await _settle(tester);
    final spot = _atTop(r, 4);
    await tester.pump(const Duration(seconds: 1));
    await _finish(tester);
    final stored = {for (final k in r.prefs.getKeys()) k: r.prefs.get(k)!};
    for (final crop in [false, true]) {
      r = await _pump(tester, id: 'resume', crop: crop, page: 4, stored: stored);
      expect(_atTop(r, 4), closeTo(spot, 0.03), reason: 'crop $crop');
      await _finish(tester);
    }
  });

  testWidgets('a chapter put above the reader moves nothing on screen', (tester) async {
    _know('b');
    _know('a', borders: const PageBorders(0.05, 0, 0.05, 0));
    final r = await _pump(tester, id: 'b', crop: true);
    _position(tester).jumpTo(700);
    await _settle(tester);
    final spot = _atTop(r, 1);
    r.feed.value = ReaderFeed.of([_chapter('a'), _chapter('b')]);
    await _settle(tester);
    expect(r.engine.value.chapterId, 'b');
    expect(_atTop(r, 1), closeTo(spot, 0.001));
    await _finish(tester);
  });

  testWidgets('real pictures: scanned off the shown bitmap, no second decode, then shown cut', (tester) async {
    final dir = Directory.systemTemp.createTempSync('mm-crop-');
    addTearDown(() => dir.deleteSync(recursive: true));
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
        ..drawColor(const Color(0xFFFFFFFF), BlendMode.src)
        ..drawRect(const Rect.fromLTRB(40, 0, 360, 1200), Paint()..color = const Color(0xFF335577));
      final png = await (await recorder.endRecording().toImage(400, 1200)).toByteData(format: ui.ImageByteFormat.png);
      for (var n = 1; n <= 8; n++) {
        File('${dir.path}/$n.webp').writeAsBytesSync(png!.buffer.asUint8List());
      }
    });
    imageCache.clear();
    final r = await _pump(tester, id: 'real', crop: true, folder: dir.path);
    final held = find.byWidgetPredicate((w) => w is ReaderPageImage && w.hold, skipOffstage: false);
    // Each scan crosses real time a few times, one after the other.
    for (var i = 0; i < 100 && held.evaluate().isNotEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await _settle(tester);
    }
    expect(held, findsNothing);
    expect(r.engine.pageToViewport(1, 0.1, 0).dx, inInclusiveRange(0, 8), reason: 'the drawing starts beside the edge (39 px in when whole), never past it');
    expect(r.engine.pageToViewport(1, 0.1, 0).dx, r.engine.pageToViewport(3, 0.1, 0).dx);
    expect(imageCache.currentSize, lessThanOrEqualTo(9), reason: 'the eight pages and the small tint sample');
    await _finish(tester);
  });

  testWidgets('a page is held until its borders are known; one that fails is shown whole', (tester) async {
    final r = await _pump(tester, id: 'held', crop: true, folder: '/nonexistent');
    bool held() => tester.widget<ReaderPageImage>(find.byType(ReaderPageImage).first).hold;
    expect(held(), isTrue);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await _settle(tester);
    expect(held(), isFalse, reason: 'there is no such file');
    expect(r.engine.pageToViewport(1, 0, 0).dx, 0);
    await _finish(tester);
  });
}
