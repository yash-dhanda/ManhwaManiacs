import 'dart:math' as math;

import 'package:manhwamaniacs/core/utils/text_fold.dart';
import 'package:manhwamaniacs/features/library_import/mihon_backup.dart';
import 'package:manhwamaniacs/features/sources/models/source.dart';

/// A series on one of the server's sources that may be the one in the backup.
class ImportCandidate {
  ImportCandidate({required this.sourceId, required this.sourceName, required this.seriesKey, required this.title, this.author});
  final String sourceId, sourceName, seriesKey, title;
  final String? author;

  // Kept: a big library compares every followed title with every series of the backup.
  late final String _folded = foldTitle(title);
  late final Set<String> _titleWords = _words(_folded);
}

/// What a series was matched to. [sure] means the first candidate is the same series; otherwise the
/// reader has to choose, and none may be imported until they do.
typedef ImportMatch = ({List<ImportCandidate> candidates, bool sure});

const int _maxChoices = 5;

/// A title as it is compared: no case, accents, apostrophes or punctuation.
String foldTitle(String s) => foldDiacritics(s)
    .toLowerCase()
    .replaceAll(RegExp("['’‘`´]"), '')
    .replaceAll('&', ' and ')
    .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true), ' ')
    .trim();

String _squash(String s) => foldTitle(s).replaceAll(' ', '');

/// Whether [url] is the address of the series our source calls [key].
bool _urlNames(String url, String key) {
  if (key.isEmpty) return false;
  try {
    final uri = Uri.parse(url);
    return '/${uri.pathSegments.join('/')}/'.contains('/$key/') || uri.queryParameters.values.contains(key);
  } catch (_) {
    return false; // Not an address.
  }
}

Set<String> _words(String folded) => folded.split(' ').where((w) => w.isNotEmpty).toSet();

bool _authorsDiffer(String? a, String? b) {
  final x = _words(foldTitle(a ?? '')), y = _words(foldTitle(b ?? ''));
  return x.isNotEmpty && y.isNotEmpty && x.intersection(y).isEmpty;
}

/// How much two titles share, 0 to 1.
double _likeness(Set<String> x, Set<String> y) => x.isEmpty || y.isEmpty ? 0 : 2 * x.intersection(y).length / (x.length + y.length);

class SeriesMatcher {
  SeriesMatcher(List<SourceSummary> sources)
      : _named = {for (final s in sources) ...{_squash(s.name): s, _squash(s.id): s}},
        // A backup holds comics only, so a novel of the same name is never the one.
        _comics = {for (final s in sources) if (s.contentKind != kNovelContentKind) s.id: s};

  final Map<String, SourceSummary> _named, _comics;

  /// Our source for the one [s] came from: by the source's name in the backup, then by the host in the
  /// series' address. A name like `Webtoons.com` also counts without its ending.
  SourceSummary? ownSource(BackupSeries s) {
    for (final name in [s.sourceName ?? '', Uri.tryParse(s.url)?.host ?? '']) {
      final labels = name.trim().split('.');
      final hit = _named[_squash(name)] ?? (labels.length > 1 ? _named[_squash(labels[labels.length - 2])] : null);
      if (hit != null) return _comics[hit.id];
    }
    return null;
  }

  /// Picks the series that is [s] out of [found]. Sure only for the address of its own source, or for
  /// one of its exact titles that a single series of that source carries, with no other author and no
  /// other language; everything close to that is a choice for the reader.
  ImportMatch match(BackupSeries s, List<ImportCandidate> found) {
    final seen = <(String, String)>{};
    final own = ownSource(s)?.id;
    final all = [
      for (final c in found)
        if (_comics.containsKey(c.sourceId) && seen.add((c.sourceId, c.seriesKey))) c,
    ];
    final candidates = [...all.where((c) => c.sourceId == own), ...all.where((c) => c.sourceId != own)];

    for (final c in candidates) {
      if (c.sourceId == own && _urlNames(s.url, c.seriesKey)) return (candidates: [c], sure: true);
    }
    final titles = {for (final t in [s.title, ...s.altTitles]) foldTitle(t)}..remove('');
    final exact = [for (final c in candidates) if (titles.contains(c._folded)) c];
    for (final c in exact) {
      final language = _comics[c.sourceId]!.language;
      if (exact.where((o) => o.sourceId == c.sourceId).length == 1 &&
          !_authorsDiffer(s.author, c.author) &&
          (c.sourceId == own || language == null || language == 'en')) {
        return (candidates: [c], sure: true);
      }
    }
    final words = [for (final t in titles) _words(t)];
    final close = [
      for (final (i, c) in candidates.indexed) (at: i, c: c, like: [for (final w in words) _likeness(w, c._titleWords)].fold<double>(0, math.max)),
    ].where((x) => x.like >= 0.5).toList()
      ..sort((a, b) => a.like == b.like ? a.at - b.at : b.like.compareTo(a.like));
    return (candidates: [for (final x in close.take(_maxChoices)) x.c], sure: false);
  }
}
