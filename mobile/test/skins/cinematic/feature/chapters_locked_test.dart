// ignore_for_file: require_trailing_commas, directives_ordering
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/core/time/clock.dart';
import 'package:manhwamaniacs/core/time/lock_ticker.dart';
import 'package:manhwamaniacs/features/sources/models/source_series.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/feature/feature_data.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/feature/manga/manga_view.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/feature/manga/schedule_row.dart';

import 'feature_test_support.dart';

/// The series page with chapters 1 and 2 open and chapter 3 in early access until [until], on a clock the test moves.
FeatureData _data(DateTime until) {
  final base = fixtureData('manga-ongoing');
  SourceChapterSummary ch(int n, {DateTime? lock}) =>
      SourceChapterSummary(id: 'c$n', sourceId: 'demo', seriesId: 'k', title: 'Chapter $n', number: n.toDouble(), pageCount: 20, lockedUntil: lock);
  return FeatureData(sourceId: base.sourceId, seriesKey: base.seriesKey, series: base.series, chapters: [ch(1), ch(2), ch(3, lock: until)]);
}

Future<({FeatureRig rig, void Function(Duration) move})> _pump(WidgetTester tester, DateTime start, DateTime until) async {
  var now = start;
  final rig = FeatureRig(extra: [clockProvider.overrideWithValue(() => now)]);
  await pumpFeature(tester, rig: rig, child: MangaFeatureView(data: _data(until)));
  await tester.drag(find.byType(NestedScrollView), const Offset(0, -600));
  await frames(tester);
  return (rig: rig, move: (Duration d) => now = now.add(d));
}

void main() {
  // The real wall clock: the series page's other rules (Download, bulk ranges) read the device clock for "is it locked".
  final start = DateTime.now().toUtc();
  final until = start.add(const Duration(hours: 4, minutes: 12));

  testWidgets('a locked chapter among two open ones counts down in its own row and opens by itself at the instant', (tester) async {
    final p = await _pump(tester, start, until);
    expect(find.byType(ScheduleRow), findsNWidgets(3));
    expect(find.textContaining('OPENS IN 4 H 12 MIN'), findsOneWidget);
    // Only the locked row says so: the open ones keep their date line.
    expect(find.textContaining('OPENS IN'), findsOneWidget);

    p.move(const Duration(minutes: 1));
    await tester.pump(const Duration(minutes: 1));
    expect(find.textContaining('OPENS IN 4 H 11 MIN'), findsOneWidget);

    p.move(const Duration(hours: 4, minutes: 11));
    await tester.pump(const Duration(hours: 4, minutes: 11));
    expect(find.textContaining('OPENS IN'), findsNothing);
    expect(find.byType(ScheduleRow), findsNWidgets(3));
    // Nobody is listening any more: no timer is left behind.
    final container = ProviderScope.containerOf(tester.element(find.byType(ScheduleRow).first));
    expect(container.read(lockTickerProvider).isTicking, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the locked row says "opens in" to a screen reader and the open rows do not', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, start, until);
    expect(find.bySemanticsLabel(RegExp(r'^Chapter 3.*opens in 4 hours 12 minutes$')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('opens in')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    handle.dispose();
  });

  testWidgets('tapping the locked row still opens it the usual way (the reader explains the wait) and asks for the chapter', (tester) async {
    var now = start;
    final opened = <String>[];
    final (:rig, :router) = await pumpFeatureRouter(
      tester,
      extra: [clockProvider.overrideWithValue(() => now)],
      size: const Size(390, 1800),
      routes: [
        GoRoute(path: '/', builder: (c, s) => Scaffold(body: MangaFeatureView(data: _data(until)))),
        GoRoute(
          path: '/reader/:s/:k/:c',
          builder: (c, s) {
            opened.add(s.pathParameters['c']!);
            return const Scaffold(body: Text('reader'));
          },
        ),
      ],
    );
    await tester.drag(find.byType(NestedScrollView), const Offset(0, -600));
    await frames(tester);
    await tester.tap(find.byType(ScheduleRow).first);
    await frames(tester, 600);
    expect(opened, ['c3']);
    expect(rig.rec.manifests, contains('c3'));
    expect(tester.takeException(), isNull);
    router.pop();
    await frames(tester, 600);
    now = now.add(const Duration(minutes: 1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Download on a locked chapter queues nothing and says so; on an open one it queues it', (tester) async {
    final p = await _pump(tester, start, until);
    Future<void> menu(String label) async {
      await tester.tap(find.byTooltip('Chapter options').first);
      await frames(tester);
      await tester.tap(find.widgetWithText(ListTile, label));
      await frames(tester, 600);
    }

    await menu('Download');
    expect(p.rig.rec.enqueued, isEmpty);
    expect(find.text('Chapter 3 is not open yet.'), findsOneWidget);

    await tester.tap(find.byTooltip('Chapter options').at(1));
    await frames(tester);
    await tester.tap(find.widgetWithText(ListTile, 'Download'));
    await frames(tester, 600);
    expect(p.rig.rec.enqueued.single.map((q) => q.id.chapterKey), ['c2']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('select mode: Next 10 and All leave the locked chapter out and tapping it selects nothing', (tester) async {
    final p = await _pump(tester, start, until);
    await tester.tap(find.text('Select'));
    await tester.pump();
    await tester.tap(find.byType(ScheduleRow).first);
    await tester.pump();
    expect(find.text('Select chapters to download'), findsOneWidget);

    await tester.tap(find.text('NEXT 10'));
    await tester.pump();
    expect(find.text('2 SELECTED · 0 ALREADY SAVED'), findsOneWidget);
    await tester.tap(find.text('Download 2'));
    await tester.pump();
    expect(p.rig.rec.enqueued.single.map((q) => q.id.chapterKey).toSet(), {'c1', 'c2'});
    await tester.pumpWidget(const SizedBox());
  });
}
