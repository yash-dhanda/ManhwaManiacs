import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/core/error/app_error.dart';
import 'package:manhwamaniacs/core/utils/result.dart';
import 'package:manhwamaniacs/features/collections/providers/collections_provider.dart';
import 'package:manhwamaniacs/features/downloads/providers/mature_gate_provider.dart';
import 'package:manhwamaniacs/features/home/providers/home_feed_provider.dart';
import 'package:manhwamaniacs/features/library/models/collection.dart';
import 'package:manhwamaniacs/features/library/models/followed_series.dart';
import 'package:manhwamaniacs/features/library/models/series_detail.dart';
import 'package:manhwamaniacs/features/library/providers/dashboard_providers.dart';
import 'package:manhwamaniacs/features/library/providers/library_list_provider.dart';
import 'package:manhwamaniacs/features/library/providers/shelf_provider.dart';
import 'package:manhwamaniacs/features/library/repositories/library_repository.dart';
import 'package:manhwamaniacs/features/library/utils/all_followed.dart';
import 'package:manhwamaniacs/features/library/utils/bulk_runner.dart';
import 'package:manhwamaniacs/features/library/utils/mark_read.dart';
import 'package:manhwamaniacs/features/library_import/import_match.dart';
import 'package:manhwamaniacs/features/library_import/mihon_backup.dart';
import 'package:manhwamaniacs/features/profiles/providers/profiles_providers.dart';
import 'package:manhwamaniacs/features/reader/models/reading_progress.dart';
import 'package:manhwamaniacs/features/reader/repositories/reader_repository.dart';
import 'package:manhwamaniacs/features/sources/models/source_search_group.dart';
import 'package:manhwamaniacs/features/sources/repositories/sources_repository.dart';
import 'package:manhwamaniacs/features/updates/providers/updates_provider.dart';
import 'package:manhwamaniacs/shared/providers/repository_providers.dart';

/// Requests in flight at once: one search already asks every source.
const int _atOnce = 3;

/// The wait after a 429 that names none.
const Duration _defaultWait = Duration(seconds: 12);

enum ImportStep { pick, reading, matching, review, importing }

class ImportItem {
  const ImportItem(this.series, {this.candidates = const [], this.sure = false, this.pick, this.checked = false, this.inLibrary = false, this.error});
  final BackupSeries series;
  final List<ImportCandidate> candidates;
  final bool sure;

  /// The candidate to import, or null to leave the series out.
  final int? pick;

  /// Every search for it was answered.
  final bool checked;

  /// Already followed, so only its read chapters are new.
  final bool inLibrary;
  final String? error;

  ImportItem picked(int? i) => ImportItem(series, candidates: candidates, sure: sure, pick: i, checked: checked, inLibrary: inLibrary, error: error);
  ImportItem failed() => ImportItem(series, candidates: candidates, sure: sure, pick: pick, checked: checked, inLibrary: inLibrary, error: "Couldn't import this one.");
}

class LibraryImportState {
  const LibraryImportState({this.step = ImportStep.pick, this.items = const [], this.done = 0, this.total = 0, this.adultLeftOut = 0, this.message, this.failed = false});
  final ImportStep step;
  final List<ImportItem> items;

  /// Progress of the running step.
  final int done, total;

  /// 18+ series left out because the profile's 18+ setting is off.
  final int adultLeftOut;

  /// What the last step ended with; [failed] when it is bad news.
  final String? message;
  final bool failed;

  int get chosen => items.where((i) => i.pick != null).length;
}

/// Overridden in widget tests, which cannot wait for an isolate.
final backupReaderProvider = Provider<Future<List<BackupSeries>> Function(String path)>((ref) => (path) => compute(readMihonBackupFile, path));

/// Importing a library from Mihon or Tachiyomi. Nothing is written before [import]. Leaving the page or
/// switching profile stops it between two requests; every write it makes can be repeated without effect, so the way to
/// go on is to run it again.
final libraryImportProvider = NotifierProvider.autoDispose<LibraryImportController, LibraryImportState>(LibraryImportController.new, name: 'libraryImport');

/// One running search or import.
class _Run {
  _Run(Ref ref) : library = ref.read(libraryRepositoryProvider), reader = ref.read(readerRepositoryProvider), sources = ref.read(sourcesRepositoryProvider);

  // Read once: the provider may be gone while the last request is still out.
  final LibraryRepository library;
  final ReaderRepository reader;
  final SourcesRepository sources;
  final cancel = BulkCancel();
  final _stopped = Completer<void>();
  Future<void>? _hold;

  void stop() {
    cancel.stop();
    if (!_stopped.isCompleted) _stopped.complete();
  }

  Future<void> _sleep(Duration d) {
    final done = Completer<void>();
    final timer = Timer(d, done.complete);
    _stopped.future.then((_) {
      timer.cancel();
      if (!done.isCompleted) done.complete();
    });
    return done.future;
  }

  /// [call], waiting first while the server has asked for quiet, and again after a 429.
  Future<Result<T>> ask<T>(Future<Result<T>> Function() call) async {
    for (var tries = 0;; tries++) {
      while (_hold != null && !cancel.stopped) {
        final hold = _hold;
        await hold;
        if (identical(hold, _hold)) _hold = null;
      }
      if (cancel.stopped) return const Err(UnknownError(message: 'Stopped'));
      final r = await call();
      final e = r.isErr ? r.error : null;
      if (e is! ApiError || e.statusCode != 429 || tries == 4) return r;
      _hold = _sleep(e.retryAfter ?? _defaultWait);
    }
  }
}

class LibraryImportController extends AutoDisposeNotifier<LibraryImportState> {
  _Run? _run;

  @override
  LibraryImportState build() {
    ref.watch(activeProfileProvider.select((p) => p?.id));
    ref.listen(matureGateOpenProvider, (_, __) {}); // Loaded by the time a file is chosen.
    ref.onDispose(() {
      _run?.stop();
      _run = null;
    });
    return const LibraryImportState();
  }

  _Run _start() {
    _run?.stop();
    return _run = _Run(ref);
  }

  void stop() => _run?.stop();

  /// Reads the backup at [path] and looks its series up.
  Future<void> open(String path) async {
    final run = _start();
    state = const LibraryImportState(step: ImportStep.reading);
    final List<BackupSeries> all;
    try {
      all = await ref.read(backupReaderProvider)(path);
    } catch (e) {
      if (identical(run, _run)) state = LibraryImportState(message: (e is BackupFileError ? e : BackupFileError.notABackup).message, failed: true);
      return;
    }
    if (!identical(run, _run)) return;
    final adult = ref.read(matureGateOpenProvider) ? 0 : all.where((s) => s.adult).length;
    final items = [for (final s in all) if (adult == 0 || !s.adult) ImportItem(s)];
    state = LibraryImportState(items: items, adultLeftOut: adult, message: all.isEmpty ? 'This backup has no library series in it.' : null, failed: all.isEmpty);
    if (items.isNotEmpty) await match();
  }

  /// Chooses candidate [pick] for [item], or leaves it out.
  void choose(ImportItem item, int? pick) => _show(ImportStep.review, items: [for (final i in state.items) identical(i, item) ? i.picked(pick) : i], message: state.message, failed: state.failed);

  void _show(ImportStep step, {List<ImportItem>? items, int done = 0, int total = 0, String? message, bool failed = false}) =>
      state = LibraryImportState(step: step, items: items ?? state.items, done: done, total: total, adultLeftOut: state.adultLeftOut, message: message, failed: failed);

  /// Looks up every series that has not been looked up yet.
  Future<void> match() async {
    final run = _start();
    final items = [...state.items];
    final todo = [for (var i = 0; i < items.length; i++) if (!items[i].checked) i];
    _show(ImportStep.matching, total: todo.length);
    final sources = await run.ask(run.sources.listSources);
    final followed = sources.isErr ? Err<List<FollowedSeries>>(sources.error) : await run.ask(() => listAllFollowed(run.library));
    if (!identical(run, _run)) return;
    if (followed.isErr) {
      _show(ImportStep.review, message: run.cancel.stopped ? null : "Couldn't reach the server.", failed: true);
      return;
    }
    final names = {for (final s in sources.value) s.id: s.name};
    final shelf = [
      for (final f in followed.value)
        ImportCandidate(sourceId: f.sourceId, sourceName: names[f.sourceId] ?? f.sourceId, seriesKey: f.seriesKey, title: f.title),
    ];
    final matcher = SeriesMatcher(sources.value);
    await runBulk<int>(
      todo,
      (i) async {
        items[i] = await _find(run, items[i].series, matcher, shelf);
        return const Ok(null);
      },
      concurrency: _atOnce,
      cancel: run.cancel,
      onProgress: (done, _) {
        if (identical(run, _run)) _show(ImportStep.matching, done: done, total: todo.length);
      },
    );
    if (identical(run, _run)) _show(ImportStep.review, items: items);
  }

  /// The library first, so a series already followed is never followed twice; then the source it came
  /// from; then the reader's own sources; then all the others.
  static Future<ImportItem> _find(_Run run, BackupSeries s, SeriesMatcher matcher, List<ImportCandidate> shelf) async {
    final mine = matcher.match(s, shelf);
    if (mine.sure) return ImportItem(s, candidates: mine.candidates, sure: true, pick: 0, checked: true, inLibrary: true);

    final query = s.title.length > 150 ? s.title.substring(0, 150) : s.title;
    final found = <ImportCandidate>[...mine.candidates];
    var answered = true;
    ImportItem? sure() {
      final m = matcher.match(s, found);
      return m.sure ? ImportItem(s, candidates: m.candidates, sure: true, pick: 0, checked: true) : null;
    }

    final own = matcher.ownSource(s);
    if (own != null) {
      final r = await run.ask(() => run.sources.listSeries(own.id, query: query));
      if (r.isOk) {
        found.addAll([
          for (final x in r.value.items) ImportCandidate(sourceId: own.id, sourceName: own.name, seriesKey: x.id, title: x.title, author: x.author),
        ]);
      }
      if (sure() case final hit?) return hit;
    }
    for (int? tier = 1; tier != null;) {
      final asked = tier;
      final Result<GroupedSearchResult> r = await run.ask(() => run.sources.searchGrouped(query, tier: asked));
      if (r.isErr) {
        answered = false;
        break;
      }
      for (final g in r.value.groups) {
        if (g.source == null) continue;
        found.addAll([
          for (final x in g.items) ImportCandidate(sourceId: g.source!, sourceName: g.sourceName, seriesKey: x.seriesId, title: x.title, author: x.author),
        ]);
      }
      if (sure() case final hit?) return hit;
      tier = asked == 1 ? r.value.nextTier : null;
    }
    return ImportItem(s, candidates: matcher.match(s, found).candidates, checked: answered, error: answered || run.cancel.stopped ? null : "The search didn't work.");
  }

  /// Follows every chosen series and marks its chapters read.
  Future<void> import() async {
    final run = _start();
    final container = ref.container;
    final items = [...state.items];
    final todo = [for (var i = 0; i < items.length; i++) if (items[i].pick != null) i];
    final imported = <int>{};
    var chapters = 0, missed = 0;
    String? full;
    _show(ImportStep.importing, total: todo.length);
    final shelves = _Shelves(run);
    await runBulk<int>(
      todo,
      (i) async {
        final r = await _write(run, items[i], shelves);
        if (r.isOk) {
          imported.add(i);
          chapters += r.value;
          return const Ok(null);
        }
        final e = r.error;
        if (e is ApiError && e.code == 'follow_limit_reached') {
          full = 'Your library is full, so the rest was left out.';
          run.stop();
        }
        if (!run.cancel.stopped) {
          missed++;
          items[i] = items[i].failed();
        }
        return Err(e);
      },
      concurrency: _atOnce,
      cancel: run.cancel,
      onProgress: (done, failed) {
        if (identical(run, _run)) _show(ImportStep.importing, done: done + failed, total: todo.length);
      },
    );
    if (imported.isNotEmpty) _refresh(container);
    if (!identical(run, _run)) return;
    _show(
      ImportStep.review,
      items: [for (var i = 0; i < items.length; i++) if (!imported.contains(i)) items[i]],
      message: [
        'Imported ${imported.length} series and marked $chapters ${chapters == 1 ? 'chapter' : 'chapters'} read.',
        if (full != null) full! else if (run.cancel.stopped) 'Stopped before the end.' else if (missed > 0) "$missed didn't work. You can try them again.",
        if (shelves.failed) "Some collections couldn't be filled.",
      ].join(' '),
      failed: missed > 0 || full != null || shelves.failed,
    );
  }

  /// One series, in an order that is right wherever it stops: followed, then read chapters, then
  /// collections. Answers the number of chapters newly marked read.
  static Future<Result<int>> _write(_Run run, ImportItem item, _Shelves shelves) async {
    final to = item.candidates[item.pick!];
    final row = await run.ask(() => run.library.follow(sourceId: to.sourceId, seriesKey: to.seriesKey));
    if (row.isErr) return Err(row.error);
    var marked = 0;
    if (item.series.read.isNotEmpty) {
      final detail = await run.ask(() => run.library.getSeries(row.value.id));
      if (detail.isErr) return Err(detail.error);
      // The source was down when the series was followed: nothing to mark yet, so it must be tried again.
      if (detail.value.chapters.isEmpty && detail.value.knownChapters.isEmpty) return const Err(UnknownError(message: 'No chapters'));
      for (final chunk in chunksOf200(importedReadRows(item.series, detail.value))) {
        final r = await run.ask(() => run.reader.saveProgressBatch(chunk));
        if (r.isErr) return Err(r.error);
        marked += chunk.length;
      }
    }
    for (final name in item.series.categories) {
      await shelves.add(name, row.value);
    }
    if (run.cancel.stopped) return const Err(UnknownError(message: 'Stopped'));
    return Ok(marked);
  }

  /// The screens behind this one show the library as it was.
  static void _refresh(ProviderContainer c) {
    try {
      c
        ..invalidate(libraryListProvider)
        ..invalidate(shelfProvider)
        ..invalidate(shelfCountsProvider)
        ..invalidate(updatesProvider)
        ..invalidate(continueReadingProvider)
        ..invalidate(homeFeedProvider)
        ..invalidate(collectionsProvider);
    } on StateError {
      // The app is closing.
    }
  }
}

/// The rows that mark [s]'s read chapters on [d]: matched by number, and only chapters not finished
/// here yet. Each carries the time Mihon read it, so Continue and History keep their order.
List<ProgressPush> importedReadRows(BackupSeries s, SeriesDetail d) {
  DateTime? newest;
  for (final at in s.read.values) {
    if (at != null && (newest == null || at.isAfter(newest))) newest = at;
  }
  // The server takes a time older than five years for a broken clock and stamps the row "now".
  final oldest = DateTime.now().toUtc().subtract(const Duration(days: 4 * 365));
  return [
    for (final c in d.chapters.isNotEmpty ? d.chapters : d.knownChapters)
      if (c.number != null && s.read.containsKey(chapterNumberKey(c.number!)) && !(d.progress[c.key]?.isCompleted ?? false))
        ...manualReadRows(
          [(sourceId: d.sourceId, seriesKey: d.seriesKey, chapterKey: c.key, chapterNumber: c.number, pageCount: c.pageCount ?? 0, completed: false)],
          at: switch (s.read[chapterNumberKey(c.number!)] ?? newest ?? s.addedAt) {
            final at? => at.isBefore(oldest) ? oldest : at,
            null => null,
          },
        ),
  ];
}

/// Mihon's categories as collections of the same name, made when first needed.
class _Shelves {
  _Shelves(this._run);
  final _Run _run;
  final Map<String, Future<int?>> _ids = {};
  late final Future<Result<List<Collection>>> _existing = _run.ask(_run.library.listCollections);
  bool failed = false;

  Future<void> add(String name, FollowedSeries s) async {
    final id = await _ids.putIfAbsent(name.toLowerCase(), () => _idOf(name));
    final ok = id != null && (await _run.ask(() => _run.library.addSeriesToCollection(id, sourceId: s.sourceId, seriesKey: s.seriesKey))).isOk;
    if (!ok && !_run.cancel.stopped) failed = true;
  }

  Future<int?> _idOf(String name) async {
    final existing = await _existing;
    // Without the list a second collection of the same name could be made.
    if (existing.isErr) return null;
    for (final c in existing.value) {
      if (!c.smart && c.name.toLowerCase() == name.toLowerCase()) return c.id;
    }
    final made = await _run.ask(() => _run.library.createCollection(name: name.length > 255 ? name.substring(0, 255) : name));
    return made.isOk ? made.value.id : null;
  }
}
