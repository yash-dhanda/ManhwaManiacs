import 'dart:async';

import 'package:manhwamaniacs/core/logging/app_logger.dart';

/// Width the grids ask for on every recent phone (a third of the screen at 3x), and the one the server prepares.
const int kPrefetchCoverWidth = 480;

/// Covers downloading at once. They are ~40 KB each and already rendered on the server, so this is a few seconds' work per
/// source and leaves the connection to whatever the reader is doing.
const int kPrefetchLanes = 6;

/// Saves the covers of every source's front pages to the phone, so a source opens with its pictures already there.
///
/// The list comes from `GET /sources/covers`, ordered so each source gets its first covers before any gets its last. Covers
/// already on the phone are skipped, which makes every run after the first a quick look for new titles.
class CoverPrefetcher {
  CoverPrefetcher({required this.fetchList, required this.savedUrls, required this.save, required this.mayRun, this.lanes = kPrefetchLanes});

  /// Absolute, width-qualified cover URLs: exactly what the cover widgets ask the cache for.
  final Future<List<String>> Function() fetchList;
  final Future<Set<String>> Function() savedUrls;
  final Future<void> Function(String url) save;

  /// Checked before every cover: false while the app is in the background or signed out.
  final bool Function() mayRun;
  final int lanes;

  bool _running = false;

  /// How many covers were saved. A failed cover is skipped; the next run tries it again.
  Future<int> run() async {
    if (_running || !mayRun()) return 0;
    _running = true;
    var saved = 0;
    var failuresInARow = 0;
    try {
      final wanted = await fetchList();
      final have = await savedUrls();
      final next = wanted.where((url) => !have.contains(url)).iterator;
      Future<void> lane() async {
        // A server that stopped answering fails every cover: give up until the next run.
        while (mayRun() && failuresInARow < 12 && next.moveNext()) {
          final url = next.current;
          try {
            await save(url);
            saved++;
            failuresInARow = 0;
          } catch (_) {
            failuresInARow++;
          }
        }
      }

      await Future.wait([for (var i = 0; i < lanes; i++) lane()]);
    } catch (e) {
      appLogger.d('Cover prefetch skipped: $e');
    } finally {
      _running = false;
    }
    return saved;
  }
}
