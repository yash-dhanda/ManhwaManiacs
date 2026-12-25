// ignore_for_file: directives_ordering
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/downloads/providers/mature_gate_provider.dart';
import 'package:manhwamaniacs/features/library_import/library_import_controller.dart';
import 'package:manhwamaniacs/features/library_import/mihon_backup.dart';
import 'package:manhwamaniacs/features/sources/models/source.dart';
import 'package:manhwamaniacs/shared/providers/repository_providers.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_button.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_checkbox.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_radio.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/settings/pages/import_page.dart';

import '../../../features/library_import/fake_server.dart';
import '../../../screenshots/support/shot_harness.dart' show loadAppFonts;
import '../downloads/downloads_rig.dart' show settle;
import 'settings_rig.dart';

SourceSummary _src(String id, String name) => SourceSummary(id: id, name: name, description: '', browsable: true, supportsImport: false);

const _long = 'The Extraordinarily Long Title of a Returned Hero Who Only Wanted to Open a Small Bakery';

FakeServer _server() => FakeServer(
      sources: [_src('mangadex', 'MangaDex'), _src('weebcentral', 'Weeb Central')],
      catalogue: {
        'mangadex': {'solo': 'Solo Leveling', 'long': _long},
        'weebcentral': {'omni': 'Omniscient Reader', 'omni2': 'Omniscient Reader: The Lengthy Second Story of the Omniscient Reader'},
      },
    );

List<Override> _overrides(FakeServer s, List<BackupSeries> backup, {bool gate = true}) => [
      libraryRepositoryProvider.overrideWithValue(s.library),
      readerRepositoryProvider.overrideWithValue(s.reader),
      sourcesRepositoryProvider.overrideWithValue(s.sourcesRepo),
      matureGateOpenProvider.overrideWith((ref) => gate),
      backupReaderProvider.overrideWithValue((_) async => backup),
    ];

final _backup = [
  BackupSeries(title: 'Solo Leveling', sourceName: 'MangaDex', categories: ['Best'], read: {1: null, 2: null}),
  BackupSeries(title: _long, read: {1: null}),
  BackupSeries(title: 'Omniscient Reader Side Story', sourceName: 'Gone Scans', read: {1: null}),
  const BackupSeries(title: 'Zzz', sourceName: 'Gone Scans'),
  const BackupSeries(title: 'Night', adult: true),
];

Future<void> _tap(WidgetTester t, Finder f) async {
  unawaited(Scrollable.ensureVisible(t.element(f), alignment: 0.5));
  await t.pump();
  await t.tap(f);
  await settle(t, ms: 400);
}

void main() {
  setUpAll(loadAppFonts); // the row breaks depend on the real letter widths

  for (final (name, size, inset) in [
    ('upright', const Size(440, 956), const FakeViewPadding(top: 62, bottom: 34)),
    ('sideways', const Size(956, 440), const FakeViewPadding(left: 62, right: 62, bottom: 21)),
  ]) {
    testWidgets('iPhone 17 Pro Max $name: the three groups fit and clear the Island', (t) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      t.view
        ..padding = inset
        ..viewPadding = inset;
      final s = _server();
      final c = await pumpSettings(t, path: '/settings/import', size: size, platform: TargetPlatform.iOS, more: _overrides(s, _backup, gate: false));
      expect(find.widgetWithText(CineButton, 'Choose backup file'), findsOneWidget);
      unawaited(c.read(libraryImportProvider.notifier).open('x')); // its timers only run while the test pumps
      await settle(t);
      for (final group in ['FOUND · 2', 'NOT SURE · 1', 'NOT FOUND · 1']) {
        expect(find.text(group), findsOneWidget);
      }
      expect(find.text('Import 2 series'), findsWidgets);
      expect(find.textContaining('1 series from 18+ sources was left out'), findsOneWidget);
      expect(find.text('Night'), findsNothing);
      final page = t.getRect(find.byType(ImportPage));
      for (final e in find.descendant(of: find.byType(ImportPage), matching: find.byType(RichText)).evaluate()) {
        final box = e.renderObject! as RenderBox;
        final left = box.localToGlobal(Offset.zero).dx;
        expect(left, greaterThanOrEqualTo(inset.left), reason: '${e.widget}');
        expect(left + box.size.width, lessThanOrEqualTo(size.width - inset.right), reason: '${e.widget}');
      }
      expect(page.width, greaterThan(300));
      expect(t.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('turning the phone keeps the review', (t) async {
    final s = _server();
    final c = await pumpSettings(t, path: '/settings/import', size: const Size(440, 956), more: _overrides(s, _backup));
    unawaited(c.read(libraryImportProvider.notifier).open('x')); // its timers only run while the test pumps
    await settle(t);
    t.view.physicalSize = const Size(956, 440);
    await settle(t);
    expect(find.text('NOT FOUND · 2'), findsOneWidget);
  });

  testWidgets('a guess is imported only once chosen, and an unticked series is left out', (t) async {
    final s = _server();
    await pumpPage(t, ImportPage(filePicker: () async => 'x'), more: _overrides(s, _backup));
    await _tap(t, find.text('Choose backup file'));
    await settle(t);
    expect(find.text('Your categories become collections with the same names.'), findsOneWidget);
    await _tap(t, find.byType(CineCheckbox).at(1));
    expect(find.text('Import 1 series'), findsWidgets);
    await _tap(t, find.byWidgetPredicate((w) => w is CineRadio<int?> && w.value == 0));
    expect(find.text('Import 2 series'), findsWidgets);
    await _tap(t, find.text('Import 2 series').first);
    await settle(t);
    expect(s.follows, unorderedEquals([('mangadex', 'solo'), ('weebcentral', 'omni')]));
    expect(find.text('Imported 2 series and marked 3 chapters read.'), findsOneWidget);
    expect(find.text(_long), findsOneWidget, reason: 'still there to import later');
  });

  testWidgets('a file that is no backup says so', (t) async {
    await pumpPage(t, ImportPage(filePicker: () async => 'x'), more: [
      ..._overrides(_server(), const []),
      backupReaderProvider.overrideWithValue((_) async => throw BackupFileError.notABackup),
    ],);
    await _tap(t, find.text('Choose backup file'));
    expect(find.text("This isn't a Mihon or Tachiyomi backup."), findsOneWidget);
  });

  testWidgets('a big library draws in parts', (t) async {
    final s = _server();
    await pumpPage(t, ImportPage(filePicker: () async => 'x'), more: _overrides(s, [for (var i = 0; i < 100; i++) BackupSeries(title: 'Nobody$i')]));
    await _tap(t, find.text('Choose backup file'));
    await settle(t);
    expect(find.textContaining('Nobody'), findsNWidgets(40));
    await _tap(t, find.text('Show 40 more'));
    expect(find.textContaining('Nobody'), findsNWidgets(80));
    expect(find.text('Show 20 more'), findsOneWidget);
  });

  testWidgets('every profile gets the row, not only an administrator', (t) async {
    await pumpSettings(t, path: '/settings/profile', rig: SettingsRig(admin: false));
    await _tap(t, find.text('Import from Mihon or Tachiyomi'));
    await settle(t);
    expect(find.byType(ImportPage), findsOneWidget);
  });
}
