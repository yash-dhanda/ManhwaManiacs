import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/features/library_import/import_match.dart';
import 'package:manhwamaniacs/features/library_import/library_import_controller.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_banner_strip.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_button.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_progress.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_radio.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/rows/cine_row.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/settings/settings_kit.dart';
import 'package:manhwamaniacs/skins/cinematic/tokens.g.dart';
import 'package:manhwamaniacs/skins/cinematic/type.dart';

/// Rows a group starts with and grows by: the page is not a lazy list and a library can hold a thousand.
const int _rowsAtOnce = 40;

/// Import from Mihon or Tachiyomi (`/settings/import`): choose a backup, review what was found, import.
class ImportPage extends ConsumerStatefulWidget {
  const ImportPage({super.key, this.filePicker});

  /// Test hook: resolves with a path instead of opening the picker.
  final Future<String?> Function()? filePicker;

  @override
  ConsumerState<ImportPage> createState() => _ImportPageState();
}

class _ImportPageState extends ConsumerState<ImportPage> {
  final Map<String, int> _shown = {};

  Future<void> _choose() async {
    final path = await (widget.filePicker ?? _pick)();
    if (path == null || !mounted) return;
    _shown.clear();
    await ref.read(libraryImportProvider.notifier).open(path);
  }

  // Any file: iPhone has no type for .tachibk and would grey it out. The reader checks what it is.
  Future<String?> _pick() async => (await FilePicker.platform.pickFiles())?.files.single.path;

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(libraryImportProvider);
    final run = ref.read(libraryImportProvider.notifier);
    if (!ref.watch(hasActiveProfileProvider)) return const NoProfileBanner();
    final offline = ref.watch(settingsOfflineProvider);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: switch (s.step) {
      ImportStep.reading => _working('Reading the backup', null),
      ImportStep.matching => _working('Looking for your series: ${s.done} of ${s.total}', s, stop: run.stop),
      ImportStep.importing => _working('Importing: ${s.done} of ${s.total}', s, stop: run.stop),
      ImportStep.pick || ImportStep.review => [
          if (s.message != null) CineBannerStrip(line: s.message!, tone: s.failed ? CineBannerTone.correction : CineBannerTone.note),
          if (s.items.isEmpty) ...[
            const SettingsCaption('Adds your series and the chapters you have read to this profile. Nothing already here is lost.'),
            const SettingsCaption('In Mihon, open Settings, Data and storage, Create backup. Then choose that file here.'),
          ],
          if (s.adultLeftOut > 0)
            SettingsCaption('${s.adultLeftOut} series from 18+ sources ${s.adultLeftOut == 1 ? 'was' : 'were'} left out, because 18+ is off for this profile. You can turn it on in Settings, Content.'),
          if (offline) const SettingsCaption('Needs a connection.'),
          if (s.items.isNotEmpty) ..._review(s, run, offline),
          Padding(
            padding: EdgeInsets.only(top: context.cine.space3),
            child: Align(
              alignment: Alignment.centerLeft,
              child: CineButton(
                label: s.items.isEmpty ? 'Choose backup file' : 'Choose another file',
                variant: s.items.isEmpty ? CineButtonVariant.primary : CineButtonVariant.quiet,
                onPressed: offline ? null : () => unawaited(_choose()),
              ),
            ),
          ),
        ],
    },);
  }

  List<Widget> _working(String line, LibraryImportState? s, {VoidCallback? stop}) {
    final c = context.cine;
    return [
      CineRoleText(line, c.typeUi),
      SizedBox(height: c.space3),
      if (s == null) const CineIndeterminateRule() else CineRuleProgress(value: s.total == 0 ? 0 : s.done / s.total, semanticLabel: line),
      if (stop != null) ...[
        SizedBox(height: c.space3),
        const SettingsCaption('Keep this page open until it finishes. If you leave, you can run it again.'),
        Align(alignment: Alignment.centerLeft, child: CineButton(label: 'Stop', variant: CineButtonVariant.secondary, onPressed: stop)),
      ],
    ];
  }

  List<Widget> _review(LibraryImportState s, LibraryImportController run, bool offline) {
    final found = [for (final i in s.items) if (i.sure) i];
    final unsure = [for (final i in s.items) if (!i.sure && i.candidates.isNotEmpty) i];
    final missing = [for (final i in s.items) if (i.candidates.isEmpty) i];
    final unchecked = s.items.where((i) => !i.checked).length;
    Widget go() => Padding(
          padding: EdgeInsets.only(top: context.cine.space3),
          child: Align(
            alignment: Alignment.centerLeft,
            child: CineButton(label: 'Import ${s.chosen} series', onPressed: offline || s.chosen == 0 ? null : () => unawaited(run.import())),
          ),
        );
    return [
      if (s.items.any((i) => i.pick != null && i.series.categories.isNotEmpty)) const SettingsCaption('Your categories become collections with the same names.'),
      go(),
      ..._group('Found', found, (i) => CineRow(
            title: i.series.title,
            caption: _foundLine(i),
            errorText: i.error,
            selectMode: true,
            selected: i.pick != null,
            onSelectedChanged: (on) => run.choose(i, on ? 0 : null),
          ),),
      ..._group('Not sure', unsure, (i) => _UnsureRow(item: i, onPick: (n) => run.choose(i, n))),
      ..._group('Not found', missing, (i) => CineRow(
            title: i.series.title,
            caption: i.error ?? (i.checked ? i.series.sourceName : 'Not looked up yet.'),
          ),),
      if (unchecked > 0) quietAction('Look up $unchecked more', offline ? null : () => unawaited(run.match())),
      if (unsure.length + missing.length > 0 && s.chosen > 0) go(),
    ];
  }

  List<Widget> _group(String name, List<ImportItem> items, Widget Function(ImportItem) row) {
    if (items.isEmpty) return const [];
    final shown = _shown[name] ?? _rowsAtOnce;
    final rest = items.length - shown;
    return [
      SettingsKicker('$name · ${items.length}'.toUpperCase()),
      for (final i in items.take(shown)) row(i),
      if (rest > 0) quietAction('Show ${rest < _rowsAtOnce ? rest : _rowsAtOnce} more', () => setState(() => _shown[name] = shown + _rowsAtOnce)),
    ];
  }
}

String _chapters(ImportItem i) => switch (i.series.read.length) { 0 => 'no chapters read', 1 => '1 chapter read', final n => '$n chapters read' };

String _foundLine(ImportItem i) {
  final c = i.candidates.first;
  return [
    if (foldTitle(c.title) != foldTitle(i.series.title)) c.title,
    i.inLibrary ? 'In your library from ${c.sourceName}' : c.sourceName,
    _chapters(i),
  ].join(' · ');
}

/// A series with only near matches: nothing is imported for it until one is chosen.
class _UnsureRow extends StatelessWidget {
  const _UnsureRow({required this.item, required this.onPick});
  final ImportItem item;
  final ValueChanged<int?> onPick;

  @override
  Widget build(BuildContext context) {
    final c = context.cine;
    return Container(
      padding: EdgeInsets.symmetric(vertical: c.space3),
      decoration: BoxDecoration(border: Border(bottom: c.ruleHair)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CineRoleText(item.series.title, c.typeTitle),
        CineRoleText(item.error ?? [if (item.series.sourceName != null) item.series.sourceName!, _chapters(item)].join(' · '), c.typeCaption, color: item.error == null ? c.colorInk45 : c.colorProof),
        CineRadio<int?>(value: null, groupValue: item.pick, onChanged: onPick, label: "Don't import"),
        for (final (n, x) in item.candidates.indexed)
          CineRadio<int?>(
            value: n,
            groupValue: item.pick,
            onChanged: onPick,
            label: [x.title, x.sourceName, if (x.author?.isNotEmpty ?? false) x.author!].join(' · '),
          ),
      ],),
    );
  }
}
