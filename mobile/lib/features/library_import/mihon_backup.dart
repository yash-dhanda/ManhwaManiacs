import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:manhwamaniacs/features/downloads/utils/mature_filter.dart';

/// Reads the library out of a Mihon or Tachiyomi backup: gzip around one protobuf `Backup` message.
/// Field numbers are those of Mihon's `data/backup/models` (Backup, BackupManga, BackupChapter,
/// BackupHistory, BackupCategory, BackupSource). Forks add fields of their own; all unknown ones are skipped.

/// One library series of a backup.
class BackupSeries {
  const BackupSeries({
    required this.title,
    this.altTitles = const [],
    this.author,
    this.url = '',
    this.sourceName,
    this.categories = const [],
    this.read = const {},
    this.addedAt,
    this.adult = false,
  });

  final String title;
  final List<String> altTitles;
  final String? author;

  /// The series' address on its source, usually only the path.
  final String url;
  final String? sourceName;
  final List<String> categories;

  /// Read chapters by number, with when each was read if the backup says.
  final Map<double, DateTime?> read;
  final DateTime? addedAt;

  /// Its source or its genres are 18+.
  final bool adult;
}

/// A file that cannot be imported; [message] is shown as it is.
class BackupFileError implements Exception {
  const BackupFileError(this.message);
  final String message;

  static const notABackup = BackupFileError("This isn't a Mihon or Tachiyomi backup.");
  static const oldFormat = BackupFileError('This is an old backup format. Make a new backup in Mihon and choose that one.');

  @override
  String toString() => message;
}

const int _maxFile = 64 << 20;
const int _maxUnpacked = 256 << 20;

/// Chapter numbers are 32-bit floats in a backup and doubles here (10.1 is not 10.1).
double chapterNumberKey(double n) => (n * 1000).round() / 1000;

/// For `compute`: the file is read and parsed off the UI thread.
List<BackupSeries> readMihonBackupFile(String path) {
  final file = File(path);
  if (file.lengthSync() > _maxFile) throw BackupFileError.notABackup;
  return parseMihonBackup(file.readAsBytesSync());
}

/// The library series of a backup. Throws a [BackupFileError] for anything else.
List<BackupSeries> parseMihonBackup(Uint8List file, {int maxUnpacked = _maxUnpacked}) {
  try {
    final packed = file.length > 2 && file[0] == 0x1f && file[1] == 0x8b;
    final bytes = packed ? _unzip(file, maxUnpacked) : file;
    if (_isOldJson(bytes)) throw BackupFileError.oldFormat;
    return _backup(_Proto(bytes));
  } on BackupFileError {
    rethrow;
  } catch (_) {
    // Whatever a cut-off or foreign file trips over (a range, a zlib error), the answer is the same.
    throw BackupFileError.notABackup;
  }
}

Uint8List _unzip(Uint8List file, int max) {
  final out = BytesBuilder(copy: false);
  final sink = gzip.decoder.startChunkedConversion(_Capped(out, max));
  for (var at = 0; at < file.length; at += 1 << 16) {
    sink.add(Uint8List.sublistView(file, at, (at + (1 << 16)).clamp(0, file.length)));
  }
  sink.close();
  // The decoder hands over a cut-off file without a word; the last four bytes say how long it should be.
  if (ByteData.sublistView(file).getUint32(file.length - 4, Endian.little) != out.length) throw const FormatException();
  return out.takeBytes();
}

class _Capped implements Sink<List<int>> {
  _Capped(this._out, this._max);
  final BytesBuilder _out;
  final int _max;

  @override
  void add(List<int> data) {
    if (_out.length + data.length > _max) throw const FormatException();
    _out.add(data);
  }

  @override
  void close() {}
}

bool _isOldJson(Uint8List b) {
  if (b.isEmpty || b[0] != 0x7b) return false; // {
  return latin1.decode(b).contains('"mangas"');
}

final RegExp _adultSource = RegExp('hentai|porn|doujin|xxx|adult|muses|18', caseSensitive: false);

List<BackupSeries> _backup(_Proto p) {
  final series = <Uint8List>[];
  final categories = <int, String>{};
  final sources = <int, String>{};
  var known = false;
  for (var f = p.next(); f != 0; f = p.next()) {
    if (p.wire != 2 || (f != 1 && f != 2 && f != 101)) {
      p.skip();
      continue;
    }
    known = true;
    final m = p.bytes();
    if (f == 1) {
      series.add(m);
    } else if (f == 2) {
      var name = '', order = 0;
      final c = _Proto(m);
      for (var g = c.next(); g != 0; g = c.next()) {
        switch (g) {
          case 1 when c.wire == 2:
            name = c.text().trim();
          case 2 when c.wire == 0:
            order = c.integer();
          default:
            c.skip();
        }
      }
      if (name.isNotEmpty) categories[order] = name;
    } else {
      var name = '', id = 0;
      final s = _Proto(m);
      for (var g = s.next(); g != 0; g = s.next()) {
        switch (g) {
          case 1 when s.wire == 2:
            name = s.text().trim();
          case 2 when s.wire == 0:
            id = s.integer();
          default:
            s.skip();
        }
      }
      if (name.isNotEmpty) sources[id] = name;
    }
  }
  if (!known) throw const FormatException();
  return [for (final m in series) _series(_Proto(m), categories, sources)].nonNulls.toList();
}

/// Null for a series that was only read, never added to the library.
BackupSeries? _series(_Proto p, Map<int, String> categories, Map<int, String> sources) {
  var url = '', title = '', source = 0, added = 0, favourite = true;
  String? author;
  final genres = <String>[], altTitles = <String>[], inCategories = <String>{};
  final chapters = <(String, double)>[];
  final history = <String, DateTime>{};
  for (var f = p.next(); f != 0; f = p.next()) {
    switch (f) {
      case 1 when p.wire == 0:
        source = p.integer();
      case 2 when p.wire == 2:
        url = p.text();
      case 3 when p.wire == 2:
        title = p.text().trim();
      case 5 when p.wire == 2:
        author = p.text().trim();
      case 7 when p.wire == 2:
        genres.add(p.text());
      case 13 when p.wire == 0:
        added = p.integer();
      case 16 when p.wire == 2:
        final c = _readChapter(_Proto(p.bytes()));
        if (c != null) chapters.add(c);
      case 17 when p.wire == 0:
        // A series names its categories by their order, not by their id.
        final name = categories[p.integer()];
        if (name != null) inCategories.add(name);
      case 100 when p.wire == 0:
        favourite = p.integer() != 0;
      case 104 when p.wire == 2:
        var chapter = '', at = 0;
        final h = _Proto(p.bytes());
        for (var g = h.next(); g != 0; g = h.next()) {
          switch (g) {
            case 1 when h.wire == 2:
              chapter = h.text();
            case 2 when h.wire == 0:
              at = h.integer();
            default:
              h.skip();
          }
        }
        final when = _date(at);
        if (when != null) history[chapter] = when;
      case 114 when p.wire == 2:
        altTitles.add(p.text().trim());
      default:
        p.skip();
    }
  }
  if (!favourite || title.isEmpty) return null;
  final read = <double, DateTime?>{};
  for (final (chapterUrl, number) in chapters) {
    final at = history[chapterUrl], had = read[number];
    read[number] = at == null || (had != null && had.isAfter(at)) ? had : at;
  }
  final sourceName = sources[source];
  return BackupSeries(
    title: title,
    altTitles: altTitles,
    author: author,
    url: url,
    sourceName: sourceName,
    categories: inCategories.toList(),
    read: read,
    addedAt: _date(added),
    adult: ratingFromGenres(genres) != null || (sourceName != null && _adultSource.hasMatch(sourceName)),
  );
}

/// The url and number of a chapter marked read; null for one that is unread or has no number.
(String, double)? _readChapter(_Proto p) {
  var url = '', read = false, number = 0.0;
  String? exact;
  for (var f = p.next(); f != 0; f = p.next()) {
    switch (f) {
      case 1 when p.wire == 2:
        url = p.text();
      case 4 when p.wire == 0:
        read = p.integer() != 0;
      case 9 when p.wire == 5:
        number = p.float();
      case 15 when p.wire == 2:
        exact = p.text();
      default:
        p.skip();
    }
  }
  final n = double.tryParse(exact ?? '') ?? number;
  return read && n.isFinite && n >= 0 ? (url, chapterNumberKey(n)) : null;
}

DateTime? _date(int ms) => ms > 0 && ms < 4102444800000 ? DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true) : null;

/// Just enough protobuf for the messages above. Anything malformed throws.
class _Proto {
  _Proto(this._b);
  final Uint8List _b;
  int _at = 0;
  int wire = 0;

  /// The next field number, 0 at the end.
  int next() {
    if (_at == _b.length) return 0;
    final tag = integer();
    wire = tag & 7;
    if (tag >>> 3 == 0) throw const FormatException();
    return tag >>> 3;
  }

  int integer() {
    var v = 0;
    for (var shift = 0; shift < 70; shift += 7) {
      final x = _b[_at++];
      v |= (x & 0x7f) << shift;
      if (x < 0x80) return v;
    }
    throw const FormatException();
  }

  Uint8List bytes() => _take(integer());

  String text() => utf8.decode(bytes(), allowMalformed: true);

  double float() => ByteData.sublistView(_take(4)).getFloat32(0, Endian.little);

  void skip() {
    switch (wire) {
      case 0:
        integer();
      case 1:
        _take(8);
      case 2:
        bytes();
      case 5:
        _take(4);
      default:
        throw const FormatException();
    }
  }

  Uint8List _take(int n) {
    if (n < 0 || n > _b.length - _at) throw const FormatException();
    return Uint8List.sublistView(_b, _at, _at += n);
  }
}
