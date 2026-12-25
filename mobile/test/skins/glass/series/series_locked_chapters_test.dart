import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/core/time/clock.dart';
import 'package:manhwamaniacs/core/time/lock_ticker.dart';
import 'package:manhwamaniacs/features/sources/models/source_series.dart';
import 'package:manhwamaniacs/features/sources/providers/sources_provider.dart' show SourceSeriesDetailData;
import 'package:manhwamaniacs/skins/glass/primitives/list/chapter_row.dart';
import 'package:manhwamaniacs/skins/glass/screens/series/series_detail.dart';

import '../shell/shell_rig.dart';
import 'series_rig.dart';

const _loc = '/sources/demo/series/k1000';

/// The series page with chapters 1 and 2 open and chapter 3 in early access until [until], on a clock the test moves.
Future<ShellRig> _page(WidgetTester t, DateTime Function() clock, DateTime until) async {
  final base = loadSeries(n: 1);
  SourceChapterSummary ch(int n, {DateTime? lock}) =>
      SourceChapterSummary(id: 'c$n', sourceId: 'demo', seriesId: 'k1000', title: 'Chapter $n', number: n.toDouble(), pageCount: 0, releaseDate: '2026-11-0$n', lockedUntil: lock);
  final data = SourceSeriesDetailData(series: base.series, chapters: [ch(1), ch(2), ch(3, lock: until)]);
  final r = await pumpGlassShell(t, start: _loc, extra: [...seriesOverrides(data: data), clockProvider.overrideWithValue(clock)]);
  await t.pump(const Duration(seconds: 1));
  for (var i = 0; i < 8; i++) {
    await t.pump(const Duration(milliseconds: 200));
  }
  // The rows sit under the header: bring the list into view.
  await t.dragUntilVisible(find.byKey(const ValueKey('chapter-c3')), find.byType(Scrollable).first, const Offset(0, -200));
  await t.pump(const Duration(milliseconds: 300));
  return r;
}

void main() {
  final start = DateTime.now().toUtc();
  final until = start.add(const Duration(hours: 4, minutes: 12));

  testWidgets('a locked chapter among two open ones counts down in its own row and opens by itself at the instant', (t) async {
    var now = start;
    final r = await _page(t, () => now, until);
    expect(find.byType(GlassSeriesPage), findsOneWidget);
    expect(find.byType(GlassChapterRow), findsNWidgets(3));
    expect(find.text('Opens in 4 h 12 min'), findsOneWidget);
    // The open rows keep their date line.
    expect(find.textContaining('Opens in'), findsOneWidget);

    now = now.add(const Duration(minutes: 1));
    await t.pump(const Duration(minutes: 1));
    expect(find.text('Opens in 4 h 11 min'), findsOneWidget);

    now = now.add(const Duration(hours: 4, minutes: 11));
    await t.pump(const Duration(hours: 4, minutes: 11));
    expect(find.textContaining('Opens in'), findsNothing);
    expect(find.byType(GlassChapterRow), findsNWidgets(3));
    expect(r.container.read(lockTickerProvider).isTicking, isFalse);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the locked row says "opens in" to a screen reader and the open rows do not', (t) async {
    final handle = t.ensureSemantics();
    await _page(t, () => start, until);
    expect(find.bySemanticsLabel(RegExp(r'^Chapter 3.*Opens in 4 hours 12 minutes')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Opens in')), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    handle.dispose();
  });

  testWidgets('tapping the locked row is still a tap on a pressable row (the reader explains the wait)', (t) async {
    final r = await _page(t, () => start, until);
    final row = lockedRow(t);
    expect(row.enabled, isTrue);
    expect(row.onTap, isNotNull);
    await t.tap(find.byKey(const ValueKey('chapter-c3')));
    // The dive into the reader runs first, then the route is pushed.
    for (var i = 0; i < 15; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
    expect(t.takeException(), isNull);
    expect(r.at, contains('/reader/'));
    expect(r.at, endsWith('/c3'));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('select mode: Next 10 leaves the locked chapter out and tapping it selects nothing', (t) async {
    await _page(t, () => start, until);
    await t.sendKeyEvent(LogicalKeyboardKey.keyX);
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.byKey(const ValueKey('chapter-c3')));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('0 selected'), findsOneWidget);
    await t.dragUntilVisible(find.byKey(const ValueKey('helper-Next 10')), find.byType(Scrollable).first, const Offset(0, -200));
    await t.tap(find.byKey(const ValueKey('helper-Next 10')));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('2 selected'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}

GlassChapterRow lockedRow(WidgetTester t) => t.widget<GlassChapterRow>(find.byKey(const ValueKey('chapter-c3')));
