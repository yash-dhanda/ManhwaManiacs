import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/core/error/app_error.dart';
import 'package:manhwamaniacs/features/downloads/providers/mature_gate_provider.dart';
import 'package:manhwamaniacs/features/library_import/library_import_controller.dart';
import 'package:manhwamaniacs/features/library_import/mihon_backup.dart';
import 'package:manhwamaniacs/features/profiles/models/mood.dart';
import 'package:manhwamaniacs/features/profiles/models/profile.dart';
import 'package:manhwamaniacs/features/profiles/providers/profiles_providers.dart';
import 'package:manhwamaniacs/features/sources/models/source.dart';
import 'package:manhwamaniacs/shared/providers/repository_providers.dart';

import 'backup_writer.dart';
import 'fake_server.dart';

class _Profile extends ActiveProfileNotifier {
  @override
  ActiveProfile? build() => const ActiveProfile(id: 1, name: 'A', avatarKey: null, mood: Mood.neutral);
  void change() => state = const ActiveProfile(id: 2, name: 'B', avatarKey: null, mood: Mood.neutral);
}

SourceSummary _src(String id, String name) => SourceSummary(id: id, name: name, description: '', browsable: true, supportsImport: false);

FakeServer _server() => FakeServer(
      sources: [_src('mangadex', 'MangaDex'), _src('weebcentral', 'Weeb Central')],
      catalogue: {
        'mangadex': {'solo': 'Solo Leveling', 'ragnarok': 'Solo Leveling: Ragnarok'},
        'weebcentral': {'tower': 'Tower of God', 'omni': 'Omniscient Reader'},
      },
    );

final _day = DateTime.utc(2026, 3, 4);

/// Solo Leveling on its own source, Tower of God only on another, a near miss, and one nobody has.
List<BackupSeries> _backup() => parseMihonBackup(gz(pbBackup(
      [
        pbSeries('Solo Leveling', url: '/manga/solo', categories: [1], history: {3: _day}, chapters: [pbChapter(1), pbChapter(2), pbChapter(3), pbChapter(4, read: false), pbChapter(99)]),
        pbSeries('Tower of God', source: 2, categories: [1], chapters: [pbChapter(1)]),
        pbSeries('Omniscient Reader Side Story', source: 2, chapters: [pbChapter(1)]),
        pbSeries('Zzz', source: 2),
      ],
      sources: {1: 'MangaDex', 2: 'Gone Scans'},
      categories: {1: 'Best'},
    ),),);

ProviderContainer _container(FakeServer s, {List<BackupSeries>? backup, bool gate = true}) {
  final c = ProviderContainer(overrides: [
    activeProfileProvider.overrideWith(_Profile.new),
    matureGateOpenProvider.overrideWith((ref) => gate),
    libraryRepositoryProvider.overrideWithValue(s.library),
    readerRepositoryProvider.overrideWithValue(s.reader),
    sourcesRepositoryProvider.overrideWithValue(s.sourcesRepo),
    backupReaderProvider.overrideWithValue((_) async => backup ?? _backup()),
  ],);
  addTearDown(c.dispose);
  c.listen(libraryImportProvider, (_, __) {});
  return c;
}

LibraryImportState _state(ProviderContainer c) => c.read(libraryImportProvider);
LibraryImportController _run(ProviderContainer c) => c.read(libraryImportProvider.notifier);
ImportItem _item(ProviderContainer c, String title) => _state(c).items.firstWhere((i) => i.series.title == title);

void main() {
  test('looks up, writes nothing until asked, then follows, marks read by number and fills collections', () async {
    final s = _server();
    final c = _container(s);
    await _run(c).open('x');
    expect(_state(c).step, ImportStep.review);
    expect(_item(c, 'Solo Leveling').candidates.single.seriesKey, 'solo');
    expect(_item(c, 'Tower of God').candidates.single.sourceId, 'weebcentral');
    final unsure = _item(c, 'Omniscient Reader Side Story');
    expect((unsure.sure, unsure.pick, unsure.candidates.single.seriesKey), (false, null, 'omni'));
    expect(_item(c, 'Zzz').candidates, isEmpty);
    expect(s.log.where((l) => l.contains('Solo')), ['browse mangadex Solo Leveling'], reason: 'its own source knew it, so nobody else was asked');
    expect(s.writes, 0);
    expect(_state(c).chosen, 2);

    await _run(c).import();
    expect(s.follows, unorderedEquals([('mangadex', 'solo'), ('weebcentral', 'tower')]), reason: 'the guess was never confirmed');
    expect(s.progress.keys, unorderedEquals(['solo-1.0', 'solo-2.0', 'solo-3.0', 'tower-1.0']));
    expect(s.progress['solo-3.0']!.at, _day);
    expect(s.collections, {'Best': {'mangadex/solo', 'weebcentral/tower'}});
    expect(_state(c).message, 'Imported 2 series and marked 4 chapters read.');
    expect([for (final i in _state(c).items) i.series.title], ['Omniscient Reader Side Story', 'Zzz']);
    expect(s.most, lessThanOrEqualTo(3), reason: 'a few requests at a time');

    _run(c).choose(_state(c).items.first, 0);
    await _run(c).import();
    expect(s.follows.last, ('weebcentral', 'omni'), reason: 'confirmed now');
  });

  test('a second run changes nothing and asks no source about what is already followed', () async {
    final s = _server();
    final first = _container(s);
    await _run(first).open('x');
    await _run(first).import();
    final writes = s.writes;
    s.log.clear();
    final again = _container(s);
    await _run(again).open('x');
    expect(_item(again, 'Solo Leveling').inLibrary, isTrue);
    expect(s.log.where((l) => l.contains('Solo') || l.contains('Tower')), isEmpty);
    await _run(again).import();
    expect(s.writes, writes);
    expect(s.follows.length, 2);
  });

  test('progress is only raised', () async {
    final s = _server()
      ..progress['solo-1.0'] = (page: 40, completed: true, at: null)
      ..progress['solo-2.0'] = (page: 7, completed: false, at: null)
      ..progress['solo-5.0'] = (page: 9, completed: true, at: null);
    final c = _container(s);
    await _run(c).open('x');
    await _run(c).import();
    expect(s.log, contains('progress 2'), reason: 'chapter 1 was finished here already and is not sent');
    expect([for (final k in ['1', '2', '3', '5']) s.progress['solo-$k.0']!.completed], [true, true, true, true]);
    expect([s.progress['solo-1.0']!.page, s.progress['solo-2.0']!.page, s.progress['solo-5.0']!.page], [40, 7, 9]);
    expect(s.progress['solo-4.0'], isNull, reason: 'unread in the backup');
  });

  test('a chapter read very long ago is not sent as read today', () {
    final s = _server()..follows.add(('mangadex', 'solo'));
    return s.library.getSeries(0).then((d) {
      final rows = importedReadRows(BackupSeries(title: 'x', read: {1: DateTime.utc(2015), 2: null}, addedAt: _day), d.value);
      expect(rows.first.lastReadAt!.isBefore(DateTime.now().subtract(const Duration(days: 1400))), isTrue);
      expect(DateTime.now().difference(rows.first.lastReadAt!).inDays, lessThan(5 * 365));
      expect(rows.last.lastReadAt, rows.first.lastReadAt, reason: 'without a date it takes the newest one of the series');
    });
  });

  test('a 429 holds everyone for as long as the server says, then the search goes on', () async {
    final s = _server();
    DateTime? refused;
    s.fail = (r) {
      if (refused != null || !r.startsWith('search')) return null;
      refused = DateTime.now();
      return const ApiError(statusCode: 429, code: 'rate_limited', message: '', retryAfter: Duration(milliseconds: 300));
    };
    final after = <Duration>[];
    s.onRequest = (r) {
      if (refused != null) after.add(DateTime.now().difference(refused!));
    };
    final c = _container(s);
    await _run(c).open('x');
    expect(_state(c).items.every((i) => i.checked), isTrue);
    expect(_item(c, 'Tower of God').sure, isTrue);
    // Requests already on their way when the 429 came are not counted.
    expect(after.where((d) => d.inMilliseconds > 50 && d.inMilliseconds < 280), isEmpty);
  });

  test('cancelling ends a wait at once and keeps what was found; the rest can be looked up later', () async {
    final s = _server();
    s.fail = (r) => r.startsWith('search') ? const ApiError(statusCode: 429, code: 'x', message: '', retryAfter: Duration(minutes: 5)) : null;
    final c = _container(s);
    final done = _run(c).open('x');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(_state(c).step, ImportStep.matching);
    _run(c).stop();
    await done.timeout(const Duration(seconds: 2));
    expect(_state(c).step, ImportStep.review);
    expect(_item(c, 'Solo Leveling').sure, isTrue);
    expect(_item(c, 'Tower of God').checked, isFalse);
    s.fail = null;
    await _run(c).match();
    expect(_item(c, 'Tower of God').sure, isTrue);
  });

  test('one failure does not stop the others, and only that one stays to try again', () async {
    final s = _server();
    s.fail = (r) => r.startsWith('follow weebcentral') ? const ApiError(statusCode: 502, code: 'x', message: '') : null;
    final c = _container(s);
    await _run(c).open('x');
    await _run(c).import();
    expect(s.follows, [('mangadex', 'solo')]);
    expect(_item(c, 'Tower of God').error, isNotNull);
    expect(_item(c, 'Tower of God').pick, 0);
    expect(_state(c).message, contains("1 didn't work"));
  });

  test('a source that is down when followed leaves the series to try again, so its read chapters are not lost', () async {
    final s = _server()..chapters['solo'] = const [];
    final c = _container(s);
    await _run(c).open('x');
    await _run(c).import();
    expect(_item(c, 'Solo Leveling').error, isNotNull);
  });

  test('a full library stops the import and says so', () async {
    final s = _server();
    s.fail = (r) => r.startsWith('follow') ? const ApiError(statusCode: 400, code: 'follow_limit_reached', message: '') : null;
    final c = _container(s);
    await _run(c).open('x');
    await _run(c).import();
    expect(_state(c).message, contains('Your library is full'));
  });

  test('switching profile in the middle writes nothing to the other one', () async {
    final s = _server();
    final c = _container(s);
    await _run(c).open('x');
    var sent = 0;
    s.onRequest = (r) {
      sent++;
      if (sent == 1) (c.read(activeProfileProvider.notifier) as _Profile).change();
    };
    await _run(c).import();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(s.log.where((l) => l.startsWith('progress')), isEmpty);
    expect(_state(c).step, ImportStep.pick);
  });

  test('18+ off: those series are left out and counted, never looked up', () async {
    final s = _server();
    final backup = parseMihonBackup(gz(pbBackup([pbSeries('Solo Leveling'), pbSeries('Night', source: 7)], sources: {7: 'HentaiFox'})));
    final off = _container(s, backup: backup, gate: false);
    await _run(off).open('x');
    expect(_state(off).adultLeftOut, 1);
    expect(_state(off).items.length, 1);
    expect(s.log.where((l) => l.contains('Night')), isEmpty);
    final on = _container(s, backup: backup);
    await _run(on).open('x');
    expect((_state(on).adultLeftOut, _state(on).items.length), (0, 2));
  });
}
