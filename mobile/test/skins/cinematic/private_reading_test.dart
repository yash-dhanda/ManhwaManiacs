import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/downloads/providers/downloads_scope.dart';
import 'package:manhwamaniacs/features/downloads/store/downloads_store.dart';
import 'package:manhwamaniacs/features/novels/controllers/novel_reader_controller.dart';
import 'package:manhwamaniacs/features/reader/models/reading_progress.dart';
import 'package:manhwamaniacs/features/reader/providers/private_reading_provider.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';
import 'package:manhwamaniacs/skins/cinematic/parts/private_mark.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_switch.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/discover/discover_screen.dart';

import 'discover/harness.dart' as discover;
import 'index/index_screen_test.dart' show pumpIndex, row;
import 'novel/novel_test_support.dart' show pumpNovel, settleNovel, disposeNovel, kNovelSeries, kNovelSource;
import 'reader/reader_test_support.dart';
import 'settings/settings_rig.dart' show pumpSettings;

/// What the readers hand the device store. No database: only the recording calls matter here.
class _SpyStore extends DownloadsStore {
  _SpyStore() : super(scopeId: 'u1p1', database: _none(), blobStore: _none());
  static Future<T> _none<T>() => Completer<T>().future;

  final queued = <ProgressPush>[];

  @override
  Future<void> enqueueProgress(ProgressPush push) async => queued.add(push);
}

void main() {
  const on = <String, Object>{kPrivateReadingKey: true};

  /// Keys written while reading that say nothing about what was read.
  bool trace(String k) => !k.contains('zones-seen') && !k.contains('toast');

  Set<String> traces(WidgetTester t) =>
      ProviderScope.containerOf(t.element(find.byType(MaterialApp))).read(sharedPrefsProvider).getKeys().where(trace).toSet();

  for (final origin in [ReaderRigOrigin.manifest, ReaderRigOrigin.source]) {
    for (final private in [true, false]) {
      testWidgets('manga, ${origin.name}: private $private', (t) async {
        final store = _SpyStore();
        final rig = await pumpReader(t, chapterKey: 'c1', origin: origin, prefsValues: private ? on : const {}, extra: [downloadsStoreProvider.overrideWithValue(store)]);
        final before = traces(t);
        await settleReader(t);
        for (var i = 0; i < 40; i++) {
          await t.drag(find.byType(Scrollable).first, const Offset(0, -700), warnIfMissed: false);
          await t.pump(const Duration(milliseconds: 100));
        }
        await settleReader(t);
        rig.router.pop();
        await settleReader(t);
        expect(find.text('series page'), findsOneWidget);
        final after = traces(t);
        if (private) {
          expect(store.queued, isEmpty);
          expect(rig.rec.pushed, isEmpty);
          expect(after.difference(before), isEmpty, reason: 'reading writes no preference');
        } else {
          expect(store.queued, isNotEmpty);
          expect(after.difference(before), isNotEmpty);
        }
        await disposeReader(t);
      });
    }
  }

  for (final private in [true, false]) {
    testWidgets('novel: private $private, and the next chapter still opens', (t) async {
      final store = _SpyStore();
      final rig = await pumpNovel(t, prefsValues: private ? on : const {}, extra: [downloadsStoreProvider.overrideWithValue(store)]);
      final before = traces(t);
      await settleNovel(t);
      const args = NovelReaderArgs(sourceId: kNovelSource, seriesKey: kNovelSeries, chapterKey: '1', readingLineFraction: 0.38, attribution: true);
      rig.container.read(novelReaderControllerProvider(args).notifier).next();
      await settleNovel(t, ms: 2000);
      expect(rig.container.read(novelReaderControllerProvider(args)).chapter?.chapterKey, '2');
      rig.router.go('/');
      await settleNovel(t);
      if (private) {
        expect(store.queued, isEmpty);
        expect(traces(t).difference(before), isEmpty);
      } else {
        expect(store.queued.any((p) => p.isCompleted && p.chapterKey == '1'), isTrue);
        expect(traces(t).difference(before), isNotEmpty);
      }
      await disposeNovel(t);
    });
  }

  testWidgets('a search is remembered only when reading is not private', (t) async {
    for (final private in [true, false]) {
      await discover.pumpScreen(t, const DiscoverScreen());
      final c = ProviderScope.containerOf(t.element(find.byType(DiscoverScreen)));
      await c.read(privateReadingProvider.notifier).set(private);
      await t.enterText(find.byType(EditableText).first, 'tower');
      await t.pump(const Duration(milliseconds: 400));
      expect(c.read(sharedPrefsProvider).getKeys().any((k) => k.contains('recent')), !private);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 11));
    }
  });

  testWidgets('both readers carry the mark, only while it is on', (t) async {
    for (final private in [true, false]) {
      await pumpReader(t, prefsValues: private ? on : const {});
      await settleReader(t);
      expect(find.byType(PrivateMark, skipOffstage: false), private ? findsOneWidget : findsNothing);
      await disposeReader(t);
      await pumpNovel(t, prefsValues: private ? on : const {});
      await settleNovel(t);
      expect(find.byType(PrivateMark, skipOffstage: false), private ? findsOneWidget : findsNothing);
      await disposeNovel(t);
    }
  });

  testWidgets('one sitting: a chapter opened again is where it was left, and turning it off forgets it', (t) async {
    final rig = await pumpReader(t, chapterKey: 'c1', prefsValues: on);
    await settleReader(t);
    await t.drag(find.byType(Scrollable).first, const Offset(0, -500), warnIfMissed: false);
    await settleReader(t);
    final c = ProviderScope.containerOf(t.element(find.byType(MaterialApp)));
    double offset() => t.state<ScrollableState>(find.byType(Scrollable).first).position.pixels;
    final left = offset();
    expect(left, greaterThan(100));
    rig.router.pop();
    await settleReader(t);
    unawaited(rig.router.push<void>('/read'));
    await settleReader(t);
    expect(offset(), closeTo(left, 2));
    rig.router.pop();
    await settleReader(t);
    await c.read(privateReadingProvider.notifier).set(false);
    unawaited(rig.router.push<void>('/read'));
    await settleReader(t);
    expect(offset(), lessThan(left - 100));
    await disposeReader(t);
  });

  for (final size in const [Size(440, 956), Size(956, 440), Size(320, 568)]) {
    testWidgets('the mark fits a ${size.width.round()} wide reader, large text too', (t) async {
      for (final scale in [1.0, if (size.width < 900) 2.0]) {
        await pumpReader(t, size: size, textScale: scale, platform: TargetPlatform.iOS, prefsValues: on);
        await settleReader(t);
        if (!chromeVisible(t)) await tapMenu(t, size.center(Offset.zero));
        expect(t.takeException(), isNull);
        final mark = t.getRect(find.byType(PrivateMark));
        expect(mark.width, greaterThan(20));
        await disposeReader(t);
        await pumpNovel(t, size: size, textScale: scale, platform: TargetPlatform.iOS, prefsValues: on);
        await settleNovel(t);
        expect(t.takeException(), isNull);
        await disposeNovel(t);
      }
    });
  }

  testWidgets('Index: the row turns it on, the line says so and turns it off', (t) async {
    final c = await pumpIndex(t);
    expect(find.text('Nothing you read is saved.'), findsNothing);
    await t.ensureVisible(row('Private reading'));
    await t.tap(row('Private reading'));
    await t.pump();
    expect(c.read(privateReadingProvider), isTrue);
    expect(find.text('Nothing you read is saved.'), findsOneWidget);
    await t.drag(find.byType(SingleChildScrollView).first, const Offset(0, 2000));
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.text('Turn off'));
    await t.pump();
    expect(c.read(privateReadingProvider), isFalse);
    expect(find.text('Nothing you read is saved.'), findsNothing);
    await t.pump(const Duration(seconds: 2));
  });

  testWidgets('Settings: the switch', (t) async {
    final c = await pumpSettings(t, path: '/settings/profile');
    final s = find.byWidgetPredicate((w) => w is CineSwitch && w.label == 'Private reading');
    await t.ensureVisible(s);
    await t.tap(s);
    await t.pump(const Duration(milliseconds: 600));
    expect(c.read(privateReadingProvider), isTrue);
  });
}
