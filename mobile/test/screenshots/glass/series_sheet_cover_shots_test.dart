@Tags(['screenshots'])
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/sources/models/series_enrichment.dart';
import 'package:manhwamaniacs/features/sources/models/source_series.dart';
import 'package:manhwamaniacs/features/sources/providers/series_enrichment_provider.dart';
import 'package:manhwamaniacs/features/sources/providers/sources_provider.dart' show SourceSeriesDetailData;
import 'package:manhwamaniacs/skins/glass/glass/light_angle.dart';
import 'package:manhwamaniacs/skins/glass/routes/nav_extra.dart';

import '../../skins/glass/series/series_rig.dart';
import '../glass_shell_shots_support.dart';
import '../support/shot_harness.dart';
import '../support/shot_network.dart';
import '../support/skin_shots.dart';

/// The series sheet over a real cover image (a bright, dark and red test poster served through the real cover pipeline), at the top
/// of the page and scrolled by 120 and 300 px, for the header's proof captures: the hero fades into the page with no edge, the blurred
/// backdrop is smooth, the title never sits under the actions. Written only when `MM_PROOF_DIR` is set; otherwise rasterised and
/// discarded. `MM_PROOF_PREFIX` (e.g. `before`) is put in front of each file name.

const _loc = '/sources/demo/series/k1000';
const _coverPath = '/covers/surviving.png';
final _phone = kSkinShotSizes[0];

SourceSeriesDetailData _data() {
  final base = loadSeries(n: 20);
  final recent = DateTime.now().subtract(const Duration(hours: 20)).toUtc().toIso8601String();
  return SourceSeriesDetailData(
    series: const SourceSeriesSummary(
      id: 'k1000',
      sourceId: 'demo',
      title: 'Surviving as a Fourth-Class Extra in a Ruined World',
      chapterCount: 20,
      description: '[By the Studio that brought you < Regressor of the Fallen family > and Many more! ] Six years ago, Morita Eisuke quit his job. Since then, he is struggling to make ends meet and finds himself in a ruined world he once only read about.',
      artist: 'YESWORKS',
      status: 'ongoing',
      genres: ['Action', 'Adventure', 'Fantasy', 'Psychological'],
      coverUrl: _coverPath,
    ),
    chapters: [
      for (final (i, c) in base.chapters.indexed)
        SourceChapterSummary(id: c.id, sourceId: c.sourceId, seriesId: c.seriesId, title: c.title, number: c.number, pageCount: c.pageCount, releaseDate: i == base.chapters.length - 1 ? recent : c.releaseDate),
    ],
  );
}

List<Override> _ov() => [
      ...seriesOverrides(data: _data()),
      seriesEnrichmentProvider.overrideWith((ref, k) async => const SeriesEnrichment(anilistId: 1, format: 'MANGA', official: [(site: 'Piccoma', url: 'https://piccoma.com/x')])),
      glassLightAngleProvider.overrideWith((ref) => Stream.value(kLightAngleRest)),
    ];

String _name(String n) {
  final p = (Platform.environment['MM_PROOF_PREFIX'] ?? '').trim();
  return p.isEmpty ? n : '$p-$n';
}

Future<void> _end(WidgetTester t) async {
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump(const Duration(minutes: 11));
}

void main() {
  setUpAll(loadAppFonts);
  setUpAll(setUpShotCoverCache);

  Future<ShotSession> open(WidgetTester t, {Offset? velocity}) async {
    final bytes = File('test/fixtures/series/cover_test.png').readAsBytesSync();
    addShotCovers({_coverPath: bytes});
    final s = await openShell(t, _phone, extra: [..._ov()]);
    unawaited(s.router.push<void>(_loc, extra: GlassNavExtra(velocity: velocity)));
    for (var i = 0; i < 3; i++) {
      await s.settle(600);
    }
    await pumpUntilCoversLoad(t);
    await s.settle(600);
    return s;
  }

  testWidgets('large sheet: top, 120, 300', (t) async {
    final s = await open(t, velocity: const Offset(0, -2400));
    await s.snap(_name('large-0'), _phone);
    final scroll = find.byType(Scrollable).first;
    await t.drag(scroll, const Offset(0, -120));
    await t.pump(const Duration(milliseconds: 600));
    // The header publish and its title cross-fade take two more frames.
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 150));
    }
    await s.snap(_name('large-120'), _phone);
    await t.drag(scroll, const Offset(0, -180));
    await t.pump(const Duration(milliseconds: 600));
    // The header publish and its title cross-fade take two more frames.
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 150));
    }
    await s.snap(_name('large-300'), _phone);
    await _end(t);
  });

  testWidgets('medium sheet: top', (t) async {
    final s = await open(t);
    await s.snap(_name('medium-0'), _phone);
    await _end(t);
  });

  testWidgets('full page: top', (t) async {
    final bytes = File('test/fixtures/series/cover_test.png').readAsBytesSync();
    addShotCovers({_coverPath: bytes});
    final s = await openShell(t, _phone, start: _loc, extra: _ov());
    for (var i = 0; i < 3; i++) {
      await s.settle(600);
    }
    await pumpUntilCoversLoad(t, rounds: 8);
    await s.settle(600);
    await s.snap(_name('page-0'), _phone);
    await _end(t);
  });
}
