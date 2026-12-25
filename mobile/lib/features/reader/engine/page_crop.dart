import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:manhwamaniacs/features/reader/engine/lru.dart';
import 'package:manhwamaniacs/features/reader/models/reader_page.dart';

/// A page nothing is cut from, as page fractions.
const Rect kFullPage = Rect.fromLTRB(0, 0, 1, 1);

const int _sampleWidth = 192;
const int _tolerance = 16;

/// Left standing between the cut and the first pixel that is not plain, as a share of the page.
const double _safety = 0.006;
const double _smallestCut = 0.015;
const double _largestCut = 0.2;

/// How much of a page is plain border on each side, as page fractions (the safety margin already
/// taken off, not yet limited to [_largestCut]).
@immutable
class PageBorders {
  const PageBorders(this.left, this.top, this.right, this.bottom);
  static const PageBorders none = PageBorders(0, 0, 0, 0);
  final double left, top, right, bottom;

  /// Too little on the page to tell a border from the drawing's own empty space.
  bool get narrow => left + right > 0.5;

  /// What a paged layout shows of the page.
  Rect get rect => narrow || top + bottom > 0.5
      ? kFullPage
      : Rect.fromLTRB(math.min(left, _largestCut), math.min(top, _largestCut), 1 - math.min(right, _largestCut), 1 - math.min(bottom, _largestCut));
}

/// Finds the plain white or black borders of a small [w] x [h] RGBA sample.
PageBorders findBorders(Uint8List rgba, int w, int h) => PageBorders(
      _side(rgba, start: 0, line: 4, along: 4 * w, lines: w, length: h),
      _side(rgba, start: 0, line: 4 * w, along: 4, lines: h, length: w),
      _side(rgba, start: 4 * (w - 1), line: -4, along: 4 * w, lines: w, length: h),
      _side(rgba, start: 4 * w * (h - 1), line: -4 * w, along: 4, lines: h, length: w),
    );

/// The plain share of one side: [line] steps inwards from the edge, [along] steps along it.
double _side(Uint8List px, {required int start, required int line, required int along, required int lines, required int length}) {
  final base = [0, 0, 0];
  for (var i = 0; i < length; i++) {
    for (var c = 0; c < 3; c++) {
      base[c] += px[start + i * along + c];
    }
  }
  for (var c = 0; c < 3; c++) {
    base[c] = base[c] ~/ length;
  }
  final white = base.every((v) => v >= 200);
  if (!white && !base.every((v) => v <= 48)) return 0;
  var plain = 0;
  walk:
  for (; plain < lines; plain++) {
    for (var i = 0; i < length; i++) {
      final at = start + plain * line + i * along;
      for (var c = 0; c < 3; c++) {
        if ((px[at + c] - base[c]).abs() > _tolerance) break walk;
      }
    }
  }
  final cut = (plain - 1) / lines - _safety;
  return cut < _smallestCut ? 0 : cut;
}

/// The left and right cut of one chapter in the strip: the smallest border of the pages seen so
/// far, so that every page gets the same width and no drawing is ever cut.
// shortcut: a later page with a narrower border narrows the cut from there on, upgrade by scanning whole chapters at download time.
class ChapterSideCrop {
  double _left = _largestCut, _right = _largestCut;
  final Set<int> _pages = {};

  /// Stop waiting for more pages (the opening ones are slow to load).
  bool settled = false;

  void learn(int page, PageBorders b) {
    // Within half the safety margin counts as the same border.
    if (b.left < _left - _safety / 2) _left = b.left;
    if (b.right < _right - _safety / 2) _right = b.right;
    if (!b.narrow) _pages.add(page);
  }

  bool readyFor(int chapterPages) => settled || _pages.length >= math.min(3, chapterPages);

  /// What a page shows once its own borders were learned.
  Rect get rect => _pages.isEmpty ? kFullPage : Rect.fromLTRB(_left, 0, 1 - _right, 1);
}

String pageCropKey(ReaderPage p) => p.localFile?.path ?? p.imageUrl;

/// The borders of the pages scanned this session, by [pageCropKey].
class PageBorderScans {
  final Lru<String, PageBorders> _known = Lru(4000);
  final Map<String, Future<PageBorders?>> _running = {};
  Future<void>? _last;

  PageBorders? operator [](String key) => _known[key];
  @visibleForTesting
  void operator []=(String key, PageBorders b) => _known[key] = b;

  /// Scans the picture behind [shown], which must be the provider the page is drawn with: the bitmap
  /// in the image cache is reused, never decoded again. Null when it did not load.
  Future<PageBorders?> scan(String key, ImageProvider shown) {
    final known = _known[key];
    if (known != null) return SynchronousFuture(known);
    return _running[key] ??= _scan(key, shown).whenComplete(() {
      // A block: returning the removed future would make this one wait for itself.
      _running.remove(key);
    });
  }

  Future<PageBorders?> _scan(String key, ImageProvider shown) async {
    final image = await _load(shown);
    if (image == null) return null;
    // One at a time: a burst of arriving pages must not start a burst of read-backs.
    final before = _last;
    final done = Completer<void>();
    final mine = _last = done.future;
    if (before != null) await before;
    try {
      final w = math.min(_sampleWidth, image.width);
      final h = (image.height * w / image.width).round().clamp(1, 4096);
      final small = await _shrink(image, w, h);
      final data = await small.toByteData();
      small.dispose();
      if (data == null) return null;
      return _known[key] = await compute(_find, (data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), w, h));
    } catch (_) {
      // Not knowing the borders only means the page is shown whole.
      return null;
    } finally {
      image.dispose();
      if (identical(_last, mine)) _last = null;
      done.complete();
    }
  }
}

PageBorders _find((Uint8List, int, int) s) => findBorders(s.$1, s.$2, s.$3);

Future<ui.Image?> _load(ImageProvider provider) {
  final done = Completer<ui.Image?>();
  final stream = provider.resolve(ImageConfiguration.empty);
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      if (!done.isCompleted) done.complete(info.image.clone());
      info.dispose();
      stream.removeListener(listener);
    },
    onError: (_, __) {
      if (!done.isCompleted) done.complete(null);
      stream.removeListener(listener);
    },
  );
  stream.addListener(listener);
  return done.future;
}

Future<ui.Image> _shrink(ui.Image image, int w, int h) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawImageRect(
    image,
    Offset.zero & Size(image.width.toDouble(), image.height.toDouble()),
    Offset.zero & Size(w.toDouble(), h.toDouble()),
    Paint()..filterQuality = FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(w, h);
  } finally {
    picture.dispose();
  }
}

final PageBorderScans pageBorderScans = PageBorderScans();

/// Shows the part [crop] of [child], which is laid out as the whole page and overflows this box:
/// anything placed on the page by page fractions stays on its spot.
class PageCropBox extends StatelessWidget {
  const PageCropBox({super.key, required this.crop, required this.child});
  final Rect crop;
  final Widget child;

  static double _align(double before, double after) => before + after == 0 ? 0 : 2 * before / (before + after) - 1;

  @override
  Widget build(BuildContext context) => ClipRect(
        child: FractionallySizedBox(
          alignment: Alignment(_align(crop.left, 1 - crop.right), _align(crop.top, 1 - crop.bottom)),
          widthFactor: 1 / crop.width,
          heightFactor: crop.height == 1 ? null : 1 / crop.height,
          child: child,
        ),
      );
}
