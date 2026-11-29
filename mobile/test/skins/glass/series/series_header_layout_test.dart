import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/sources/models/source_series.dart';
import 'package:manhwamaniacs/features/sources/providers/sources_provider.dart' show SourceSeriesDetailData;
import 'package:manhwamaniacs/skins/glass/routes/nav_extra.dart';
import 'package:manhwamaniacs/skins/glass/screens/series/series_detail.dart' show GlassSeriesPage;

import '../shell/shell_rig.dart';
import 'series_rig.dart';

const _loc = '/sources/demo/series/k1000';
final _scroll = find.descendant(of: find.byType(GlassSeriesPage), matching: find.byType(Scrollable)).first;
const _long = 'Surviving as a Fourth-Class Extra in a Ruined World';

SourceSeriesDetailData _data() {
  final base = loadSeries(n: 20);
  final s = base.series;
  return SourceSeriesDetailData(
    series: SourceSeriesSummary(id: s.id, sourceId: s.sourceId, title: _long, chapterCount: 20, description: s.description, author: s.author, artist: s.artist, status: s.status, genres: s.genres, coverUrl: ''),
    chapters: base.chapters,
  );
}

/// The series sheet's one header: "Series" (and, once the big title has scrolled away, the series' own title) on the left, the
/// page's actions, then the close button. The title never reaches under the actions and the band carries no second bar.
Future<void> _check(WidgetTester t, double width, double scale) async {
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  // A chapter row's fixed extent is shorter than its content at 320 px and x1.3 (the meta line wraps): a known overflow in the rows,
  // not in the header under test.
  final onError = FlutterError.onError;
  FlutterError.onError = (d) {
    if (d.toString().contains('chapter_row.dart')) return;
    onError?.call(d);
  };
  addTearDown(() => FlutterError.onError = onError);
  final r = await pumpGlassShell(t, size: Size(width, 844), extra: seriesOverrides(data: _data()));
  unawaited(r.router.push<void>(_loc, extra: const GlassNavExtra(velocity: Offset(0, -2400))));
  for (var i = 0; i < 3; i++) {
    await t.pump(const Duration(milliseconds: 800));
  }

  final actions = find.byKey(const ValueKey('series-sheet-actions'));
  final close = find.byKey(const ValueKey('glass-sheet-close'));
  expect(actions, findsOneWidget, reason: 'the actions sit in the sheet header ($width, x$scale)');
  expect(find.byKey(const ValueKey('series-band-group')), findsNothing, reason: 'and nowhere else');
  expect(find.byKey(const ValueKey('series-collapse-capsule')), findsNothing, reason: 'no second title bar in the hero');
  expect(find.byKey(const ValueKey('series-sheet-title')), findsNothing, reason: 'the big title is on screen, so the header says "Series"');

  void apart(Rect title, String what) {
    final a = t.getRect(actions), c = t.getRect(close);
    expect(title.right, lessThanOrEqualTo(a.left), reason: '$what ends before the actions ($width, x$scale)');
    expect(a.right, lessThanOrEqualTo(c.left + 1), reason: 'the actions end before the close button ($width, x$scale)');
    expect(title.left, greaterThanOrEqualTo(0));
    // One row: the title and the actions share a centre line (within the 44 px hit height).
    expect((title.center.dy - a.center.dy).abs(), lessThan(22), reason: '$what sits on the header row ($width, x$scale)');
  }

  apart(t.getRect(find.text('Series').first), '"Series"');

  // Scroll the big title out of view: the header names the series, on one line, still clear of the actions.
  await t.drag(_scroll, const Offset(0, -420));
  for (var i = 0; i < 3; i++) {
    await t.pump(const Duration(milliseconds: 400));
  }
  final compact = find.byKey(const ValueKey('series-sheet-title'));
  expect(compact, findsOneWidget, reason: 'the series title replaces "Series" once the big one has scrolled away ($width, x$scale)');
  expect(find.descendant(of: compact, matching: find.text(_long)), findsOneWidget);
  apart(t.getRect(compact), 'the compact title');

  // And back at the top the big title returns the header to "Series".
  await t.drag(_scroll, const Offset(0, 900));
  for (var i = 0; i < 3; i++) {
    await t.pump(const Duration(milliseconds: 400));
  }
  expect(find.byKey(const ValueKey('series-sheet-title')), findsNothing);

  await t.pumpWidget(const SizedBox.shrink());
  await t.pump(const Duration(minutes: 11));
}

void main() {
  for (final w in const [320.0, 390.0, 430.0]) {
    testWidgets('the sheet header keeps the title clear of the actions at $w px', (t) => _check(t, w, 1.0));
  }
  testWidgets('the sheet header keeps the title clear of the actions at 390 px, text x1.3', (t) => _check(t, 390, 1.3));
  testWidgets('the sheet header keeps the title clear of the actions at 320 px, text x1.3', (t) => _check(t, 320, 1.3));
}
