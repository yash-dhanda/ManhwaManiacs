import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/downloads/models/chapter_identity.dart';
import 'package:manhwamaniacs/features/downloads/models/download_chapter_state.dart';
import 'package:manhwamaniacs/features/downloads/models/saved_chapter.dart';
import 'package:manhwamaniacs/features/downloads/providers/background_downloads.dart';
import 'package:manhwamaniacs/features/downloads/providers/bookmark_outbox_provider.dart';
import 'package:manhwamaniacs/features/downloads/providers/download_switches_provider.dart';
import 'package:manhwamaniacs/features/downloads/providers/downloads_lifecycle_gate.dart';
import 'package:manhwamaniacs/features/downloads/providers/downloads_scope.dart';
import 'package:manhwamaniacs/features/downloads/providers/mature_gate_provider.dart';
import 'package:manhwamaniacs/features/downloads/providers/retention_maintenance_provider.dart';
import 'package:manhwamaniacs/features/downloads/queue/download_queue_controller.dart';
import 'package:manhwamaniacs/features/downloads/services/download_keep_alive.dart';
import 'package:manhwamaniacs/features/downloads/services/retention_maintenance.dart';
import 'package:manhwamaniacs/features/downloads/store/downloads_store.dart';
import 'package:manhwamaniacs/features/novels/controllers/narration_controller.dart';
import 'package:manhwamaniacs/features/reader/utils/reader_wakelock.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/test_overrides.dart';

const _channel = MethodChannel('mm/download_keep_alive');

ChapterIdentity _id(int n) => (sourceId: 'asura', seriesKey: 'solo', chapterKey: 'c$n');

class _Store extends Fake implements DownloadsStore {
  final rows = <ChapterIdentity, SavedChapter>{};

  @override
  String scopeId = 'u1p1';

  void put(int n, DownloadChapterState state, {bool? mature = false, bool audio = false}) {
    final id = audio ? audioIdentity(_id(n)) : _id(n);
    rows[id] = SavedChapter(
      rowId: n,
      scopeId: 'u1p1',
      sourceId: id.sourceId,
      seriesKey: id.seriesKey,
      chapterKey: id.chapterKey,
      chapterNumber: n.toDouble(),
      title: null,
      seriesTitle: 'Tower of Dawn',
      pageCount: 10,
      bytes: 0,
      state: state,
      pinned: false,
      readAt: null,
      createdAt: DateTime.utc(2026),
      retryCount: 0,
      error: null,
      kind: audio ? DownloadKind.audio : DownloadKind.manga,
      mature: mature,
    );
  }

  @override
  Future<List<SavedChapter>> pendingChapters({bool hideMature = false}) async => [
        for (final r in rows.values)
          if (r.state == DownloadChapterState.queued || r.state == DownloadChapterState.downloading) r,
      ];

  @override
  Future<SavedChapter?> getChapter(ChapterIdentity id) async => rows[id];
}

/// The queue as the gate sees it, driven by hand.
class _Queue extends DownloadQueueController {
  final log = <bool>[];

  @override
  final ValueNotifier<bool> working = ValueNotifier(false);

  @override
  DownloadQueueState build() => const DownloadQueueState();

  @override
  void resumePendingOnLaunch() {}

  @override
  void retryAfterStorageChange() {}

  @override
  void setForeground(bool foreground) => log.add(foreground);

  void put(DownloadQueueState next) => state = next;
}

class _Narration extends NarrationController {
  @override
  NarrationState build() => const NarrationState();
  void put(NarrationStatus status) => state = NarrationState(status: status);
}

class _Bookmarks extends Fake implements BookmarkOutboxController {
  @override
  Future<bool> flush() async => true;
  @override
  Future<bool> sync() async => true;
}

class _Retention extends Fake implements RetentionMaintenance {}

void main() {
  final store = _Store();
  late List<MethodCall> calls;
  late bool alive;
  late ProviderContainer container;
  _Queue queue() => container.read(downloadQueueControllerProvider.notifier) as _Queue;
  List<String> names() => [for (final c in calls) c.method];
  List<Map<Object?, Object?>> shown() => [for (final c in calls) if (c.method == 'show') c.arguments as Map<Object?, Object?>];

  Future<void> pumpGate(WidgetTester t, {bool ios = true}) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    calls = [];
    alive = true;
    store.rows.clear();
    store.scopeId = 'u1p1';
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return call.method == 'begin' ? alive : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    SharedPreferences.setMockInitialValues(testPrefsDefaults());
    container = ProviderContainer(
      overrides: [
        sharedPrefsProvider.overrideWithValue(await SharedPreferences.getInstance()),
        authenticatedAuthOverride(),
        activeProfileOverride(),
        activeDownloadsScopeIdProvider.overrideWithValue('u1p1'),
        downloadsStoreProvider.overrideWithValue(store),
        bookmarkOutboxControllerProvider.overrideWithValue(_Bookmarks()),
        retentionMaintenanceProvider.overrideWithValue(_Retention()),
        matureGateOpenProvider.overrideWithValue(true),
        downloadsKeepAwakeProvider.overrideWithValue((_) {}),
        downloadQueueControllerProvider.overrideWith(_Queue.new),
        narrationControllerProvider.overrideWith(_Narration.new),
        downloadKeepAliveProvider.overrideWithValue(ios ? DownloadKeepAlive() : null),
      ],
    );
    await t.pumpWidget(UncontrolledProviderScope(container: container, child: const DownloadsLifecycleGate(child: SizedBox())));
    await t.pump();
  }

  /// Unmounts, stops the timers and lets the covers timer of the gate go.
  Future<void> close(WidgetTester t) async {
    container.dispose();
    await t.pumpWidget(const SizedBox());
  }

  Future<void> run(WidgetTester t, {int chapters = 2}) async {
    for (var n = 1; n <= chapters; n++) {
      store.put(n, DownloadChapterState.queued);
    }
    queue().working.value = true;
    await t.pump();
  }

  Future<void> leave(WidgetTester t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await t.pump();
  }

  Future<void> native(bool now) => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
        _channel.name,
        const StandardMethodCodec().encodeMethodCall(MethodCall('alive', now)),
        (_) {},
      );

  group('leaving the app during a run', () {
    testWidgets('the queue goes on while iOS keeps the app alive', (t) async {
      await pumpGate(t);
      await run(t);
      await leave(t);
      expect(calls.where((c) => c.method == 'begin').single.arguments, 'none');
      expect(queue().log, isNot(contains(false)));
      await close(t);
    });

    testWidgets('it pauses when iOS does not, and goes on when the app is given its time back', (t) async {
      await pumpGate(t);
      alive = false;
      await run(t);
      await leave(t);
      expect(queue().log.last, isFalse);
      queue().working.value = false;
      await t.pump();
      expect(shown().last['paused'], isTrue, reason: 'the lock screen says so');
      expect(names(), isNot(contains('end')), reason: 'iOS may still hand the time back');

      await native(true);
      expect(queue().log.last, isTrue);
      await native(false);
      expect(queue().log.last, isFalse, reason: 'a phone call in the middle');
      await close(t);
    });

    for (final (why, ios, on, running) in [
      ('with the switch off', true, false, true),
      ('off an iPhone', false, true, true),
      ('with nothing running', true, true, false),
    ]) {
      testWidgets('$why it pauses as before', (t) async {
        await pumpGate(t, ios: ios);
        if (!on) await container.read(keepDownloadingProvider.notifier).set(false);
        if (running) await run(t);
        await leave(t);
        expect(queue().log.last, isFalse);
        expect(calls, isEmpty);
        await close(t);
      });
    }

    testWidgets('the native side is told when the narration owns the sound', (t) async {
      await pumpGate(t);
      final voice = container.read(narrationControllerProvider.notifier) as _Narration;
      voice.put(NarrationStatus.playing);
      await run(t);
      await leave(t);
      voice
        ..put(NarrationStatus.paused)
        ..put(NarrationStatus.completed);
      await t.pump();
      expect([for (final c in calls) if (c.method == 'begin' || c.method == 'narration') c.arguments], ['playing', 'paused', 'none']);
      await close(t);
    });

    testWidgets('the end of the run clears the lock screen, then lets the app go', (t) async {
      await pumpGate(t);
      await run(t);
      await leave(t);
      store.rows.clear();
      queue().working.value = false;
      await t.pump();
      expect(names().sublist(names().length - 2), ['hide', 'end']);
      expect(queue().log.last, isFalse);
      await close(t);
    });

    testWidgets('a queue paused by the user or by a full phone lets the app go at once', (t) async {
      await pumpGate(t);
      await run(t);
      await leave(t);
      queue()
        ..put(const DownloadQueueState(pauseReason: DownloadQueuePauseReason.userPaused))
        ..working.value = false;
      await t.pump();
      expect(names().last, 'end');
      await close(t);
    });

    testWidgets('a lost connection is waited for a minute, no longer', (t) async {
      await pumpGate(t);
      await run(t);
      await leave(t);
      queue().working.value = false;
      await t.pump(const Duration(seconds: 50));
      expect(names(), isNot(contains('end')));
      queue().working.value = true;
      await t.pump(const Duration(seconds: 50));
      expect(names(), isNot(contains('end')), reason: 'back online: the wait starts over');
      queue().working.value = false;
      await t.pump();
      await t.pump(const Duration(seconds: 61));
      await t.pump();
      expect(names().last, 'end');
      await close(t);
    });

    testWidgets('coming back stops the keep-alive and leaves the run and its activity alone', (t) async {
      await pumpGate(t);
      await run(t);
      await leave(t);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      expect(names().where((n) => n == 'begin'), hasLength(1), reason: 'the way back passes hidden and inactive too');
      expect(names().last, 'end');
      expect(names(), isNot(contains('hide')));
      expect(queue().log.last, isTrue);
      expect(queue().log, isNot(contains(false)));
      await close(t);
    });
  });

  group('the lock screen', () {
    testWidgets('names the series and counts chapters, a narration being part of its chapter', (t) async {
      await pumpGate(t);
      store.put(2, DownloadChapterState.queued, audio: true);
      await run(t, chapters: 4);
      expect(shown().single, {'title': 'Tower of Dawn', 'chapter': 'Chapter 2', 'done': 0, 'total': 4, 'progress': 0.0, 'paused': false});

      store
        ..put(1, DownloadChapterState.complete)
        ..put(3, DownloadChapterState.failed)
        ..rows.remove(_id(4));
      queue().put(
        DownloadQueueState(
          currentChapter: _id(2),
          live: [ChapterLiveProgress(identity: _id(2), rowId: 2, pagesDone: 5, pageTotal: 10)],
        ),
      );
      await t.pump(kActivityInterval);
      expect(shown().last, {'title': 'Tower of Dawn', 'chapter': 'Chapter 2', 'done': 1, 'total': 3, 'progress': 0.83, 'paused': false});
      await close(t);
    });

    testWidgets('changes at most every three seconds, and is repeated once a minute', (t) async {
      await pumpGate(t);
      await run(t);
      expect(shown(), hasLength(1));
      for (var page = 1; page <= 10; page++) {
        queue().put(
          DownloadQueueState(
            currentChapter: _id(1),
            live: [ChapterLiveProgress(identity: _id(1), rowId: 1, pagesDone: page, pageTotal: 10)],
          ),
        );
        await t.pump(const Duration(milliseconds: 290));
      }
      expect(shown(), hasLength(1));
      await t.pump(const Duration(milliseconds: 200));
      expect(shown(), hasLength(2));
      await t.pump(const Duration(seconds: 30));
      expect(shown(), hasLength(2), reason: 'nothing changed');
      await t.pump(const Duration(seconds: 33));
      expect(shown(), hasLength(3));
      await close(t);
    });

    testWidgets('never names an 18+ series, or one not known to be otherwise', (t) async {
      await pumpGate(t);
      store.put(1, DownloadChapterState.queued, mature: true);
      queue().working.value = true;
      await t.pump();
      expect(shown().last['title'], 'Saving chapters');
      expect(shown().last['chapter'], '');

      store.put(1, DownloadChapterState.queued);
      await t.pump(kActivityInterval);
      expect(shown().last['title'], 'Tower of Dawn');

      store.put(1, DownloadChapterState.queued, mature: null);
      await t.pump(kActivityInterval);
      expect(shown().last['title'], 'Saving chapters');
      await close(t);
    });

    testWidgets('is cleared when the run ends on screen, the switch goes off, or the profile changes', (t) async {
      await pumpGate(t);
      await run(t);
      await container.read(keepDownloadingProvider.notifier).set(false);
      await t.pump(kActivityInterval);
      expect(names().last, 'hide');

      await container.read(keepDownloadingProvider.notifier).set(true);
      await t.pump(kActivityInterval);
      expect(names().last, 'show');
      store.scopeId = 'u1p2';
      await t.pump(kActivityInterval);
      expect(names().last, 'hide');

      await t.pump(kActivityInterval);
      expect(names().last, 'show');
      queue().working.value = false;
      await t.pump();
      expect(names().last, 'hide');
      expect(names(), isNot(contains('end')));
      await close(t);
    });
  });

  test('a phone without the native side answers "not alive"', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    expect(await DownloadKeepAlive().begin('none'), isFalse);
  });
}
