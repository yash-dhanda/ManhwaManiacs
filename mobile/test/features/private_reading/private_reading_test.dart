import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/core/utils/result.dart';
import 'package:manhwamaniacs/features/downloads/models/chapter_identity.dart';
import 'package:manhwamaniacs/features/downloads/providers/downloads_scope.dart';
import 'package:manhwamaniacs/features/downloads/providers/progress_outbox_provider.dart';
import 'package:manhwamaniacs/features/downloads/store/downloads_db.dart';
import 'package:manhwamaniacs/features/novels/providers/listen_session_outbox_provider.dart';
import 'package:manhwamaniacs/features/novels/providers/novel_preferences_provider.dart';
import 'package:manhwamaniacs/features/reader/models/reading_progress.dart';
import 'package:manhwamaniacs/features/reader/providers/private_reading_provider.dart';
import 'package:manhwamaniacs/features/reader/repositories/reader_repository.dart';
import 'package:manhwamaniacs/features/sources/providers/source_progress_provider.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';
import 'package:manhwamaniacs/shared/providers/repository_providers.dart';
import 'package:manhwamaniacs/skins/skins.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/downloads_test_support.dart';
import '../../support/narration_harness.dart';
import '../../support/test_overrides.dart';

class _Repo extends Mock implements ReaderRepository {}

const ChapterIdentity _id = (sourceId: 's', seriesKey: 'k', chapterKey: 'c1');

ProgressPush _push({int page = 3}) => ProgressPush(sourceId: 's', seriesKey: 'k', chapterKey: 'c1', chapterNumber: 1, lastPage: page, pageCount: 10, timeSpentSeconds: 30);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  initSqfliteFfiForTests();
  setUpAll(() => registerFallbackValue(<ProgressPush>[]));

  late TestDownloadsHarness db;
  late SharedPreferences prefs;
  late _Repo repo;

  setUp(() async {
    db = await TestDownloadsHarness.create();
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    repo = _Repo();
    when(() => repo.saveProgressBatch(any())).thenAnswer((_) async => const Ok((saved: 1, advanced: 1)));
  });
  tearDown(() => db.dispose());

  /// The real store behind its real provider, so the wiring is tested too.
  ProviderContainer make({SkinId skin = SkinId.cinematic}) {
    final c = ProviderContainer(overrides: [
      sharedPrefsProvider.overrideWithValue(prefs),
      skinIdProvider.overrideWithValue(skin),
      activeProfileOverride(),
      activeDownloadsScopeIdProvider.overrideWithValue('u1p1'),
      downloadsDatabaseProvider.overrideWithValue(db.openDatabase()),
      blobStoreProvider.overrideWithValue(db.openBlobStore()),
      readerRepositoryProvider.overrideWithValue(repo),
    ],);
    addTearDown(c.dispose);
    return c;
  }

  Future<void> addSaved({String? readAt}) async {
    final d = await db.openDatabase();
    await d.insert(DownloadsSchema.savedChapters, {
      DownloadsSchema.colScopeId: 'u1p1',
      DownloadsSchema.colSourceId: 's',
      DownloadsSchema.colSeriesKey: 'k',
      DownloadsSchema.colChapterKey: 'c1',
      DownloadsSchema.colKind: 'manga',
      DownloadsSchema.colState: 'complete',
      DownloadsSchema.colCreatedAt: '2026-01-01T00:00:00.000Z',
      DownloadsSchema.colReadAt: readAt,
    });
  }

  Future<Object?> readAt() async {
    final d = await db.openDatabase();
    return (await d.query(DownloadsSchema.savedChapters)).single[DownloadsSchema.colReadAt];
  }

  test('off by default, stays on after a restart, and Glass never obeys it', () async {
    final c = make();
    expect(c.read(privateReadingProvider), isFalse);
    await c.read(privateReadingProvider.notifier).set(true);
    expect(c.read(privateReadingProvider), isTrue);
    expect(make().read(privateReadingProvider), isTrue);
    expect(make(skin: SkinId.glass).read(privateReadingProvider), isFalse);
  });

  test('nothing is queued or stored while it is on; everything is while it is off', () async {
    final c = make();
    await addSaved();
    final private = c.read(privateReadingProvider.notifier);
    final outbox = c.read(progressOutboxControllerProvider);
    final store = c.read(downloadsStoreProvider)!;
    Future<void> read() async {
      await outbox.save(_push());
      await store.markRead(_id);
      await c.read(sourceProgressProvider.notifier).record(sourceId: 's', seriesId: 'k', chapterId: 'c1', page: 3, pageCount: 10);
      await c.read(novelPaceStoreProvider).recordCompletion(chapterKey: 'c1', wordCount: 2500, timeSpentSeconds: 600);
    }

    await private.set(true);
    final before = prefs.getKeys();
    await read();
    expect(prefs.getKeys(), before, reason: 'no preference is written');
    expect(await store.pendingProgressOutbox(), isEmpty);
    expect(await readAt(), isNull);
    expect(c.read(sourceProgressProvider), isEmpty);
    verifyNever(() => repo.saveProgressBatch(any()));

    await private.set(false);
    await outbox.flush();
    verifyNever(() => repo.saveProgressBatch(any()));
    await read();
    verify(() => repo.saveProgressBatch(any())).called(1);
    expect(await readAt(), isNotNull);
    expect(c.read(sourceProgressProvider), hasLength(1));
    expect(outbox.ownFurthest('s', 'k'), (number: 1.0, page: 3));
    expect(c.read(novelPaceStoreProvider).samples(), hasLength(1));
  });

  test('opening a read saved chapter leaves its read stamp alone', () async {
    final c = make();
    await addSaved(readAt: '2026-01-01T00:00:00.000Z');
    await c.read(privateReadingProvider.notifier).set(true);
    await c.read(downloadsStoreProvider)!.clearReadStamp(_id);
    expect(await readAt(), isNotNull);
    await c.read(privateReadingProvider.notifier).set(false);
    await c.read(downloadsStoreProvider)!.clearReadStamp(_id);
    expect(await readAt(), isNull);
  });

  test('what was queued before it was turned on is still sent', () async {
    final c = make();
    await c.read(downloadsStoreProvider)!.enqueueProgress(_push());
    await c.read(privateReadingProvider.notifier).set(true);
    await c.read(progressOutboxControllerProvider).flush();
    verify(() => repo.saveProgressBatch(any())).called(1);
    expect(await c.read(downloadsStoreProvider)!.pendingProgressOutbox(), isEmpty);
  });

  group('listening', () {
    late NarrationHarness h;
    setUp(() async => h = await NarrationHarness.create(store: db.storeFor('u1p1')));
    tearDown(() => h.dispose());
    PrivateReading private() => h.container.read(privateReadingProvider.notifier);

    test('a private listen is never sent, not even after it is turned off', () async {
      await private().set(true);
      await h.startAndSettle(listenTarget());
      h.advance(60);
      await private().set(false);
      await h.controller.stop();
      await h.settle();
      await h.container.read(listenSessionOutboxControllerProvider).flush();
      expect(h.repo.listenBatches, isEmpty);
      expect(await h.store!.pendingListenSessions(), isEmpty);
    });

    test('the minutes on each side of a private stretch count, that stretch does not', () async {
      await h.startAndSettle(listenTarget());
      h.advance(25);
      await private().set(true);
      h.advance(100);
      await private().set(false);
      h.advance(15);
      await h.controller.stop();
      await h.waitFor(() => h.repo.listenBatches.expand((b) => b).length == 2);
      expect([for (final s in h.repo.listenBatches.expand((b) => b)) s['seconds']], [25, 15]);
    });
  });
}
