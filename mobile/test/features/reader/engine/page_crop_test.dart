import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/reader/engine/page_crop.dart';

const w = 100, h = 150;

/// A page of [ground] with [marks] drawn on it, in pixels.
Uint8List page(int ground, List<Rect> marks, {int mark = 120, int noise = 0}) {
  final random = math.Random(7);
  final out = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final inside = marks.any((r) => r.contains(Offset(x.toDouble(), y.toDouble())));
      final v = (inside ? mark : ground) + (noise == 0 ? 0 : random.nextInt(2 * noise + 1) - noise);
      out.setRange((y * w + x) * 4, (y * w + x) * 4 + 4, [v.clamp(0, 255), v.clamp(0, 255), v.clamp(0, 255), 255]);
    }
  }
  return out;
}

const art = Rect.fromLTRB(10, 15, 90, 135);

void main() {
  void cutsAround(PageBorders b) {
    expect(b.left, inInclusiveRange(0.06, 0.099));
    expect(b.right, inInclusiveRange(0.06, 0.099));
    expect(b.top, inInclusiveRange(0.06, 0.099));
    expect(b.bottom, inInclusiveRange(0.06, 0.099));
  }

  test('white, black and noisy off-white borders go, a little of each stays', () {
    cutsAround(findBorders(page(255, [art]), w, h));
    cutsAround(findBorders(page(0, [art]), w, h));
    cutsAround(findBorders(page(238, [art], noise: 5), w, h));
  });

  test('art that touches one edge keeps that edge', () {
    final b = findBorders(page(255, [art, const Rect.fromLTRB(80, 40, 100, 60)]), w, h);
    expect(b.right, 0);
    expect(b.left, greaterThan(0));
  });

  test('a page number in the margin is never cut', () {
    final b = findBorders(page(255, [art, const Rect.fromLTRB(49, 142, 51, 144)]), w, h);
    expect(b.bottom, lessThan(6 / h));
    expect(b.top, greaterThan(0));
    expect(b.left, greaterThan(0));
  });

  test('nothing is cut when unsure', () {
    expect(findBorders(page(128, [art], mark: 0), w, h).rect, kFullPage, reason: 'grey is no border colour');
    expect(findBorders(page(230, [art], noise: 40), w, h).rect, kFullPage, reason: 'textured edge');
    expect(findBorders(page(255, const [Rect.fromLTRB(0, 0, 100, 150)]), w, h).rect, kFullPage, reason: 'full bleed');
    expect(findBorders(page(255, const []), w, h).rect, kFullPage, reason: 'empty page');
    expect(findBorders(page(255, const [Rect.fromLTRB(40, 60, 60, 80)]), w, h).rect, kFullPage, reason: 'mostly empty');
  });

  test('one side never loses more than a fifth', () {
    expect(findBorders(page(255, const [Rect.fromLTRB(35, 0, 100, 150)]), w, h).rect.left, 0.2);
  });

  group('the strip cut of a chapter', () {
    test('is the smallest border of its pages, on the sides only', () {
      final c = ChapterSideCrop()
        ..learn(1, const PageBorders(0.1, 0.1, 0.12, 0.1))
        ..learn(2, const PageBorders(0.08, 0, 0.15, 0));
      expect(c.readyFor(20), isFalse);
      expect(c.readyFor(2), isTrue);
      expect(c.rect, const Rect.fromLTRB(0.08, 0, 0.88, 1));
      c.learn(3, const PageBorders(0.078, 0, 0.12, 0));
      expect(c.readyFor(20), isTrue);
      expect(c.rect.left, 0.08, reason: 'a hair less is the same border');
      c.learn(4, PageBorders.none);
      expect(c.rect, kFullPage);
    });

    test('an empty page is no evidence, a small bubble near the edge still counts', () {
      final c = ChapterSideCrop()..learn(5, const PageBorders(0.98, 0.98, 0.98, 0.98));
      expect(c.rect, kFullPage);
      c.learn(6, const PageBorders(0.1, 0, 0.1, 0));
      expect(c.rect, const Rect.fromLTRB(0.1, 0, 0.9, 1));
      c.learn(7, const PageBorders(0, 0, 0.7, 0));
      expect(c.rect.left, 0);
    });
  });

  testWidgets('a scan reads the shown picture, once', (tester) async {
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
        ..drawColor(const Color(0xFFFFFFFF), BlendMode.src)
        ..drawRect(const Rect.fromLTRB(80, 120, 720, 1080), Paint()..color = const Color(0xFF335577));
      final image = await recorder.endRecording().toImage(800, 1200);
      final provider = _Fixed(image);
      final scans = PageBorderScans();
      final results = await Future.wait([scans.scan('a', provider), scans.scan('a', provider)]);
      await scans.scan('a', provider);
      cutsAround(results.first!);
      expect(scans['a'], isNotNull);
      expect(provider.loads, 1);
      expect(await scans.scan('b', _Broken()), isNull);
      expect(scans['b'], isNull, reason: 'a failed page is tried again');
    });
  });

  testWidgets('the crop box keeps page fractions on their spot', (tester) async {
    await tester.pumpWidget(
      Center(
        child: SizedBox(
          width: 160,
          height: 80,
          child: PageCropBox(
            crop: const Rect.fromLTRB(0.1, 0.2, 0.9, 0.6),
            child: Container(key: const Key('page')),
          ),
        ),
      ),
    );
    final page = tester.getRect(find.byKey(const Key('page')));
    final box = tester.getRect(find.byType(PageCropBox));
    expect(page.width, closeTo(200, 0.01));
    expect(page.height, closeTo(200, 0.01));
    expect(page.left + 0.1 * page.width, closeTo(box.left, 0.01));
    expect(page.top + 0.2 * page.height, closeTo(box.top, 0.01));
  });
}

class _Fixed extends ImageProvider<_Fixed> {
  _Fixed(this.image);
  final ui.Image image;
  int loads = 0;
  @override
  Future<_Fixed> obtainKey(ImageConfiguration configuration) async => this;
  @override
  ImageStreamCompleter loadImage(_Fixed key, ImageDecoderCallback decode) {
    loads++;
    return OneFrameImageStreamCompleter(Future.value(ImageInfo(image: image)));
  }
}

class _Broken extends ImageProvider<_Broken> {
  @override
  Future<_Broken> obtainKey(ImageConfiguration configuration) async => this;
  @override
  ImageStreamCompleter loadImage(_Broken key, ImageDecoderCallback decode) => OneFrameImageStreamCompleter(Future.error('no'));
}
