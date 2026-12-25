import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/sources/services/cover_prefetcher.dart';

void main() {
  final urls = [for (var i = 0; i < 30; i++) 'https://x/sources/s/series/$i/cover?w=480'];

  CoverPrefetcher make(Future<void> Function(String) save, {Set<String> saved = const {}, bool Function()? mayRun}) =>
      CoverPrefetcher(fetchList: () async => urls, savedUrls: () async => saved, save: save, mayRun: mayRun ?? () => true);

  test('saves what the phone does not have, a few at a time', () async {
    var inFlight = 0, most = 0;
    final got = <String>[];
    final n = await make(
      (u) async {
        most = ++inFlight > most ? inFlight : most;
        await Future<void>.delayed(const Duration(milliseconds: 1));
        inFlight--;
        got.add(u);
      },
      saved: urls.take(10).toSet(),
    ).run();
    expect(n, 20);
    expect(got.toSet(), urls.skip(10).toSet());
    expect(most, kPrefetchLanes);
  });

  test('one bad cover is skipped; a server that fails them all ends the run', () async {
    expect(await make((u) async => u == urls[3] ? throw Exception('404') : null).run(), 29);
    var tries = 0;
    await make((_) async {
      tries++;
      throw Exception('down');
    }).run();
    expect(tries, lessThan(30));
  });

  test('stops as soon as the app may not run, and never runs twice at once', () async {
    var saves = 0;
    final p = make((_) async => saves++, mayRun: () => saves < 8);
    final both = await Future.wait([p.run(), p.run()]);
    expect(saves, lessThan(8 + kPrefetchLanes));
    expect(both[1], 0);
  });
}
