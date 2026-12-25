import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// A tiny protobuf writer, enough to make up a Mihon backup. Never a real person's file.
class Pb {
  final BytesBuilder _b = BytesBuilder();
  Uint8List get bytes => _b.toBytes();

  void raw(List<int> b) => _b.add(b);

  void varint(int v) {
    var x = v;
    while (x & ~0x7f != 0) {
      _b.addByte((x & 0x7f) | 0x80);
      x = x >>> 7;
    }
    _b.addByte(x);
  }

  void tag(int field, int wire) => varint(field << 3 | wire);

  void integer(int field, int v) {
    tag(field, 0);
    varint(v);
  }

  void blob(int field, List<int> v) {
    tag(field, 2);
    varint(v.length);
    _b.add(v);
  }

  void text(int field, String v) => blob(field, utf8.encode(v));

  void float(int field, double v) {
    tag(field, 5);
    _b.add((ByteData(4)..setFloat32(0, v, Endian.little)).buffer.asUint8List());
  }
}

Pb pbChapter(double number, {bool read = true, bool unknown = false}) {
  final c = Pb()
    ..text(1, '/chapter/$number')
    ..text(2, 'Chapter $number');
  if (read) c.integer(4, 1);
  c.float(9, number);
  if (unknown) {
    c
      ..blob(13, [1, 2, 3])
      ..tag(22, 1)
      ..raw(List.filled(8, 7));
  }
  return c;
}

Pb pbSeries(
  String title, {
  int source = 1,
  String url = '',
  String? author,
  List<Pb> chapters = const [],
  List<int> categories = const [],
  List<String> genres = const [],
  List<String> altTitles = const [],
  Map<double, DateTime> history = const {},
  bool? favourite,
}) {
  final m = Pb()
    ..integer(1, source)
    ..text(2, url)
    ..text(3, title);
  if (author != null) m.text(5, author);
  for (final g in genres) {
    m.text(7, g);
  }
  for (final c in chapters) {
    m.blob(16, c.bytes);
  }
  for (final c in categories) {
    m.integer(17, c);
  }
  if (favourite != null) m.integer(100, favourite ? 1 : 0);
  for (final e in history.entries) {
    m.blob(104, (Pb()..text(1, '/chapter/${e.key}')..integer(2, e.value.millisecondsSinceEpoch)).bytes);
  }
  for (final t in altTitles) {
    m.text(114, t);
  }
  return m;
}

/// [sources] by id, [categories] by order.
Pb pbBackup(List<Pb> series, {Map<int, String> sources = const {}, Map<int, String> categories = const {}}) {
  final b = Pb();
  for (final s in series) {
    b.blob(1, s.bytes);
  }
  for (final e in categories.entries) {
    b.blob(2, (Pb()..text(1, e.value)..integer(2, e.key)..integer(3, 900 + e.key)).bytes);
  }
  for (final e in sources.entries) {
    b.blob(101, (Pb()..text(1, e.value)..integer(2, e.key)).bytes);
  }
  return b;
}

Uint8List gz(Pb b) => Uint8List.fromList(gzip.encode(b.bytes));
