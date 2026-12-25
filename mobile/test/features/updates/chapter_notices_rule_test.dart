// ignore_for_file: directives_ordering
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The grouping and 18+ rule runs in Swift (the Dart side is not running when iOS wakes the app), so this compiles that part
/// of `ChapterNotifier.swift` on its own. Needs `swiftc` on the PATH or named by `SWIFTC`; skipped without one.
void main() {
  final swiftc = Platform.environment['SWIFTC'] ?? 'swiftc';
  bool has() {
    try {
      return Process.runSync(swiftc, ['--version']).exitCode == 0;
    } on ProcessException {
      return false;
    }
  }

  Map<String, Object?> row(int id, String series, {int? followed, num? number = 13, String? locked}) => {
        'id': id,
        'followed_series_id': followed,
        'source_id': 'src',
        'series_key': series,
        'chapter_number': number,
        'locked_until': locked,
      };

  test('grouping, the summary, the mark, bells and 18+ titles', () {
    final source = File('ios/Runner/ChapterNotifier.swift').readAsStringSync();
    final rule = source.substring(source.indexOf('// MARK: - The rule'));
    final dir = Directory.systemTemp.createTempSync('mm-notices-');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/main.swift').writeAsStringSync('''
import Foundation
$rule
let cases = try! JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile()) as! [[[String: Any]]]
let titles = ["1": "Tower of Dawn", "2": "Second"]
let out = cases.map { rows in
  chapterNotices(rows, after: 10, titles: titles, muted: [9]).map { ["title": \$0.title, "body": \$0.body, "series": \$0.target["series"] ?? ""] }
}
print(String(data: try! JSONSerialization.data(withJSONObject: out), encoding: .utf8)!)
''');
    final cases = [
      [row(11, 'a', followed: 1)],
      [row(11, 'a', followed: 1, number: 13.5)],
      [row(11, 'a', followed: 1, number: null)],
      [row(11, 'a', followed: 1, locked: '2999-01-01T00:00:00Z')],
      [row(11, 'a', followed: 1, locked: '2001-01-01T00:00:00Z')],
      // Two series, one of them already announced up to 10.
      [row(13, 'a', followed: 1), row(12, 'b', followed: 2), row(11, 'a', followed: 1), row(10, 'a', followed: 1)],
      // 18+ (left out of the titles) and a row whose follow is gone.
      [row(12, 'secret', followed: 5), row(11, 'gone')],
      // Bell off.
      [row(11, 'quiet', followed: 9)],
      [row(10, 'a', followed: 1)],
      [for (var i = 0; i < 4; i++) row(11 + i, 's$i')],
      [for (var i = 0; i < 6; i++) row(11 + i, 's${i % 5}')],
    ];
    File('${dir.path}/in.json').writeAsStringSync(jsonEncode(cases));
    final build = Process.runSync(swiftc, ['-swift-version', '5', '-o', '${dir.path}/rule', '${dir.path}/main.swift']);
    expect(build.exitCode, 0, reason: '${build.stdout}${build.stderr}');
    final run = Process.runSync('sh', ['-c', '"${dir.path}/rule" < "${dir.path}/in.json"']);
    expect(run.exitCode, 0, reason: '${run.stderr}');
    final got = [
      for (final c in jsonDecode(run.stdout as String) as List)
        [for (final n in c as List) '${(n as Map)['title']} / ${n['body']} / ${n['series']}'],
    ];
    expect(got, [
      ['Tower of Dawn / Chapter 13 is out / a'],
      ['Tower of Dawn / Chapter 13.5 is out / a'],
      ['Tower of Dawn / 1 new chapter / a'],
      ['Tower of Dawn / Chapter 13 is in early access / a'],
      ['Tower of Dawn / Chapter 13 is out / a'],
      ['Tower of Dawn / 2 new chapters / a', 'Second / Chapter 13 is out / b'],
      ['New in your library / 1 new chapter / secret', 'New in your library / 1 new chapter / gone'],
      <String>[],
      <String>[],
      [for (var i = 0; i < 4; i++) 'New in your library / 1 new chapter / s$i'],
      ['New chapters / 6 new chapters in 5 series / '],
    ]);
  }, skip: has() ? false : 'no swiftc', timeout: const Timeout(Duration(minutes: 3)),);
}
