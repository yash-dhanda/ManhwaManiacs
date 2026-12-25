import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/library_import/mihon_backup.dart';

import 'backup_writer.dart';

Matcher _fails(BackupFileError e) => throwsA(predicate((x) => x is BackupFileError && x.message == e.message, e.message));

void main() {
  final day = DateTime.utc(2025, 3, 4);

  test('reads titles, sources, categories by order, and read chapters with their dates', () {
    final list = parseMihonBackup(gz(pbBackup(
      [
        pbSeries('Tower', source: -5, url: '/manga/tower', author: 'SIU', categories: [2], altTitles: ['Sin-ui Tap'], history: {10.1: day}, chapters: [
          pbChapter(1),
          pbChapter(2, read: false),
          pbChapter(10.1),
          pbChapter(-1),
        ],),
        pbSeries('Only read once', favourite: false, chapters: [pbChapter(1)]),
        pbSeries('Nothing read', source: 9),
      ],
      sources: {-5: 'MangaDex'},
      categories: {0: 'Later', 2: 'Best'},
    ),),);
    expect([for (final s in list) s.title], ['Tower', 'Nothing read'], reason: 'a series outside the library is not imported');
    final t = list.first;
    expect([t.sourceName, t.author, t.url, t.categories, t.altTitles, t.adult], ['MangaDex', 'SIU', '/manga/tower', ['Best'], ['Sin-ui Tap'], false]);
    expect(t.read, {1.0: null, 10.1: day});
    expect(list.last.read, isEmpty);
    expect(list.last.sourceName, isNull);
  });

  test('skips the fields forks add, of every wire type', () {
    final s = pbSeries('Forked', chapters: [pbChapter(3, unknown: true)])
      ..text(800, 'custom')
      ..integer(602, 4)
      ..float(700, 1)
      ..text(100, 'a known number holding something else');
    final b = Pb()
      ..blob(600, [1, 2, 3])
      ..integer(500, 1)
      ..raw(pbBackup([s]).bytes)
      ..blob(11000, [9]);
    expect(parseMihonBackup(gz(b)).single.read.keys, [3.0]);
    expect(parseMihonBackup(b.bytes).single.title, 'Forked', reason: 'Mihon also takes a backup that is not packed');
  });

  test('18+ by genre or by the name of the source', () {
    final list = parseMihonBackup(gz(pbBackup([pbSeries('A', genres: ['Drama', 'Smut']), pbSeries('B', source: 2), pbSeries('C', source: 3)], sources: {2: 'Manhwa18.cc', 3: 'MangaDex'})));
    expect([for (final s in list) s.adult], [true, true, false]);
  });

  test('a cut-off file is refused wherever it ends, never half read', () {
    final whole = gz(pbBackup([for (var i = 0; i < 40; i++) pbSeries('Series $i', chapters: [pbChapter(i.toDouble())])]));
    for (var n = 0; n < whole.length; n++) {
      expect(() => parseMihonBackup(Uint8List.sublistView(whole, 0, n)), _fails(BackupFileError.notABackup), reason: '$n bytes');
    }
  });

  test('a huge declared length, an endless number and an endless gzip are refused', () {
    expect(() => parseMihonBackup(gz(Pb()..tag(1, 2)..varint(1 << 62))), _fails(BackupFileError.notABackup));
    expect(() => parseMihonBackup(gz(Pb()..tag(1, 2)..varint(-1))), _fails(BackupFileError.notABackup));
    expect(() => parseMihonBackup(gz(Pb()..raw(List.filled(30, 0xff)))), _fails(BackupFileError.notABackup));
    final bomb = gz(pbBackup([pbSeries('Big')..blob(6, Uint8List(4 << 20))]));
    expect(() => parseMihonBackup(bomb, maxUnpacked: 1 << 20), _fails(BackupFileError.notABackup));
    expect(parseMihonBackup(bomb).single.title, 'Big');
  });

  test('other files: not a backup, and the old JSON format says so', () {
    for (final other in [<int>[], [0x1f, 0x8b, 8, 0, 1, 2, 3, 4, 5], utf8.encode('Hello there'), utf8.encode('{"name": "x"}'), gzip.encode(utf8.encode('Just some text')), gzip.encode([])]) {
      expect(() => parseMihonBackup(Uint8List.fromList(other)), _fails(BackupFileError.notABackup), reason: '$other');
    }
    expect(() => parseMihonBackup(utf8.encode('{"version":2,"mangas":[]}')), _fails(BackupFileError.oldFormat));
  });
}
