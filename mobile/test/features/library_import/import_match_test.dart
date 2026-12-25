import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/library_import/import_match.dart';
import 'package:manhwamaniacs/features/library_import/mihon_backup.dart';
import 'package:manhwamaniacs/features/sources/models/source.dart';

SourceSummary _src(String id, String name, {String kind = kMangaContentKind, String? language}) =>
    SourceSummary(id: id, name: name, description: '', browsable: true, supportsImport: false, contentKind: kind, language: language);

final _m = SeriesMatcher([
  _src('mangadex', 'MangaDex'),
  _src('webtoons', 'WEBTOON'),
  _src('manhwa18', 'Manhwa18'),
  _src('manhwa18net', 'Manhwa18.net'),
  _src('novelfull', 'NovelFull', kind: kNovelContentKind),
  _src('baozimh', 'BaoZiMH', language: 'tw'),
]);

ImportCandidate _c(String title, {String source = 'mangadex', String key = 'k', String? author}) =>
    ImportCandidate(sourceId: source, sourceName: source, seriesKey: key, title: title, author: author);

bool _sure(String title, String found) => _m.match(BackupSeries(title: title), [_c(found)]).sure;

void main() {
  test('the same title in other clothes is sure', () {
    expect(_sure('Solo Leveling', 'SOLO  leveling!'), isTrue);
    expect(_sure("The Hero's Return", 'The Hero’s Return'), isTrue);
    expect(_sure('Pokémon & Friends', 'Pokemon and Friends'), isTrue);
    expect(_m.match(const BackupSeries(title: 'Na Honjaman Level-Up', altTitles: ['Solo Leveling']), [_c('Solo Leveling')]).sure, isTrue);
  });

  test('a near miss is never sure, only offered', () {
    for (final (a, b) in [
      ('Solo Leveling', 'Solo Leveling: Ragnarok'),
      ('Tower of God', 'Tower of God Season 2'),
      ('One Piece', 'One Piece (Colored)'),
      ('Overlord', 'The Overlord'),
      ('Re:Zero', 'Re:Zero 2'),
    ]) {
      final m = _m.match(BackupSeries(title: a), [_c(b)]);
      expect((m.sure, m.candidates.length), (false, 1), reason: '$a / $b');
    }
    expect(_m.match(const BackupSeries(title: 'Naruto'), [_c('Boruto')]).candidates, isEmpty);
    expect(_m.match(const BackupSeries(title: 'The Boxer'), [_c('The Breaker'), _c('Kingdom', key: 'x')]).candidates.map((c) => c.title), ['The Breaker']);
    expect(_sure('!!!', '???'), isFalse, reason: 'nothing left to compare');
  });

  test('the same title is not enough with another author, twice on one source, in another language, or as a novel', () {
    const s = BackupSeries(title: 'Monster', author: 'URASAWA Naoki');
    expect(_m.match(s, [_c('Monster', author: 'Naoki Urasawa')]).sure, isTrue);
    expect(_m.match(s, [_c('Monster', author: 'Kim Bo')]).sure, isFalse);
    expect(_m.match(s, [_c('Monster', key: 'a'), _c('Monster', key: 'b')]).sure, isFalse);
    expect(_m.match(s, [_c('Monster', source: 'baozimh')]).sure, isFalse);
    expect(_m.match(s, [_c('Monster', source: 'novelfull')]).candidates, isEmpty);
    expect(_m.match(s, [_c('Monster', source: 'baozimh'), _c('Monster', source: 'webtoons')]).candidates.single.sourceId, 'webtoons');
  });

  test('its own source: by name or host, and the address names the series whatever its title', () {
    expect(_m.ownSource(const BackupSeries(title: '', sourceName: 'Webtoons.com'))?.id, 'webtoons');
    expect(_m.ownSource(const BackupSeries(title: '', sourceName: 'Manhwa18.net'))?.id, 'manhwa18net');
    expect(_m.ownSource(const BackupSeries(title: '', sourceName: 'Manhwa18.cc'))?.id, 'manhwa18');
    expect(_m.ownSource(const BackupSeries(title: '', url: 'https://www.webtoons.com/en/x'))?.id, 'webtoons');
    expect(_m.ownSource(const BackupSeries(title: '', sourceName: 'NovelFull')), isNull);
    expect(_m.ownSource(const BackupSeries(title: '', sourceName: 'Gone Scans')), isNull);

    const dex = BackupSeries(title: 'Na Honjaman', sourceName: 'MangaDex', url: '/manga/32d7');
    expect(_m.match(dex, [_c('Other', key: '32'), _c('Solo Leveling', key: '32d7')]).candidates.single.seriesKey, '32d7');
    expect(_m.match(dex, [_c('Solo Leveling', source: 'webtoons', key: '32d7')]).sure, isFalse, reason: 'another source, another key');
    const naver = BackupSeries(title: 'ToG', sourceName: 'Webtoons.com', url: '/en/fantasy/tower-of-god/list?title_no=95');
    expect(_m.match(naver, [_c('Tower of God', source: 'webtoons', key: '95')]).sure, isTrue);
    const own = BackupSeries(title: 'Solo', sourceName: 'Webtoons.com');
    expect(_m.match(own, [_c('Solo'), _c('Solo', source: 'webtoons')]).candidates.single.sourceId, 'webtoons', reason: 'its own source comes first');
  });
}
