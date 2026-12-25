// ignore_for_file: directives_ordering
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:manhwamaniacs/features/novels/engine/novel_paginator.dart' show kNovelFolioBand;
import 'package:manhwamaniacs/features/sources/models/source_series.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/feature/book/contents_row.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/novel/in_page_head.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/novel/novel_paragraph.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/reader/contents_panel.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/reader/running_head.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_button.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_contents_tabs.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_sheet.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/set_heading.dart';
import 'package:manhwamaniacs/skins/cinematic/parts/library_poster.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/novel/bottom_bar.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/reader/folio_bar.dart';
import 'package:manhwamaniacs/skins/cinematic/shell/running_head.dart';
import 'package:manhwamaniacs/skins/cinematic/tokens.g.dart';
import 'package:manhwamaniacs/skins/contract.g.dart';

import '../../../screenshots/support/shot_harness.dart' show loadAppFonts;
import '../novel/novel_test_support.dart';
import '../primitives/cine_harness.dart';
import '../reader/reader_test_support.dart';
import 'qa_screens.dart';

/// What the other page checks do not cover: the Dynamic Island at the side of a turned iPhone, and the
/// keyboard, which has no return key on iPhone's plain number pads and covers the foot of the screen.
void main() {
  const keyboard = FakeViewPadding(bottom: 336);
  setUpAll(loadAppFonts); // the row breaks depend on the real letter widths

  void inset(WidgetTester t, EdgeInsets p) {
    final v = FakeViewPadding(left: p.left, top: p.top, right: p.right, bottom: p.bottom);
    t.view
      ..padding = v
      ..viewPadding = v;
    addTearDown(t.view.reset);
  }

  Future<void> onIPhone(Future<void> Function() body) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  for (final id in [ScreenId.library, ScreenId.collections, ScreenId.history, ScreenId.updates, ScreenId.downloads, ScreenId.indexHub, ScreenId.settings, ScreenId.sources]) {
    testWidgets('sideways, ${id.id} clears the Island and starts under the bar', (t) async {
      inset(t, const EdgeInsets.only(left: 62, right: 62, bottom: 21));
      await onIPhone(() async {
        final rig = await pumpQaScreen(t, kQaScreens.firstWhere((s) => s.id == id), size: const Size(956, 440));
        final bar = t.getRect(find.byType(CineRunningHead).first).bottom;
        for (final e in find.byType(RichText).hitTestable().evaluate()) {
          final box = e.renderObject! as RenderBox;
          if ((e.widget as RichText).text.toPlainText().trim().isEmpty) continue;
          expect(box.localToGlobal(Offset.zero).dx, greaterThanOrEqualTo(62), reason: '${e.widget}');
        }
        expect(t.getRect(find.byType(SetHeading).first).top, greaterThan(bar));
        await disposeQa(t, rig);
      });
    });
  }

  for (final id in [ScreenId.library, ScreenId.collections, ScreenId.profileNew]) {
    testWidgets('sideways, typing on ${id.id} stays above the keyboard', (t) async {
      inset(t, const EdgeInsets.only(left: 62, right: 62, bottom: 21));
      await onIPhone(() async {
        final rig = await pumpQaScreen(t, kQaScreens.firstWhere((s) => s.id == id), size: const Size(956, 440));
        final field = find.byType(EditableText).first;
        t.state<EditableTextState>(field).widget.focusNode.requestFocus();
        await t.pump();
        t.view.viewInsets = const FakeViewPadding(bottom: 230);
        for (var k = 0; k < 6; k++) {
          await t.pump(const Duration(milliseconds: 200)); // the scroll to the field takes a few frames
        }
        expect(t.getRect(field).bottom, lessThanOrEqualTo(440 - 230));
        expect(t.getRect(field).top, greaterThan(0));
        t.view.viewInsets = FakeViewPadding.zero;
        await disposeQa(t, rig);
      });
    });
  }

  testWidgets('a shelf shows its covers right under its actions', (t) async {
    inset(t, const EdgeInsets.only(top: 62, bottom: 34));
    await onIPhone(() async {
      final rig = await pumpQaScreen(t, kQaScreens.firstWhere((s) => s.id == ScreenId.collection), size: const Size(440, 956));
      final actions = t.getRect(find.byKey(const Key('collection-more')));
      expect(t.getRect(find.byKey(const Key('collection-edit'))).center.dy, actions.center.dy, reason: 'More dropped to a line of its own');
      expect(t.getRect(find.byType(LibraryPoster).first).top - actions.bottom, lessThan(32));
      await disposeQa(t, rig);
    });
  });

  testWidgets('tabs keep their label off the rule when nothing bounds their height', (t) async {
    final tc = TabController(length: 2, vsync: t);
    addTearDown(tc.dispose);
    await pumpCine(t, ListView(children: [
      CineContentsTabs(controller: tc, tabs: const [CineTab(folio: '01', label: 'NEW'), CineTab(folio: '02', label: 'OLD')]),
    ],),);
    await t.pump(const Duration(milliseconds: 400));
    final row = t.getRect(find.byType(CineContentsTabs));
    expect(t.getRect(find.text('NEW')).center.dy, moreOrLessEquals(row.center.dy, epsilon: 2));
  });

  testWidgets('a full-width button is as wide as its place', (t) async {
    await pumpCine(t, Center(child: SizedBox(width: 300, child: CineButton(label: 'Go', fullWidth: true, onPressed: () {}))));
    final fill = find.descendant(of: find.byType(CineButton), matching: find.byType(AnimatedContainer));
    expect(t.getSize(fill.first).width, 300);
  });

  testWidgets('a list in a sheet starts at the top, and the keyboard takes the place of the home bar', (t) async {
    inset(t, const EdgeInsets.only(top: 62, bottom: 34));
    t.view.viewInsets = keyboard;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(440, 956);
    await t.pumpWidget(MaterialApp(
      theme: ThemeData(extensions: const [cinematicTokens]),
      home: Material(
        child: CineSheet(kicker: 'K', title: 'T', child: ListView(key: const Key('list'), shrinkWrap: true, children: const [SizedBox(key: Key('row'), height: 40)])),
      ),
    ),);
    await t.pump(const Duration(milliseconds: 600));
    expect(t.getRect(find.byKey(const Key('row'))).top, t.getRect(find.byKey(const Key('list'))).top);
    final scroll = find.descendant(of: find.byType(CineSheet), matching: find.byType(SingleChildScrollView)).first;
    expect(t.getRect(scroll).bottom, 956 - 336);
    expect((t.widget<SingleChildScrollView>(scroll).padding! as EdgeInsets).bottom, 24);
  });

  testWidgets('sideways, a field low in a sheet scrolls clear of the keyboard', (t) async {
    inset(t, const EdgeInsets.only(left: 62, right: 62, bottom: 21));
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(956, 440);
    await t.pumpWidget(MaterialApp(
      theme: ThemeData(extensions: const [cinematicTokens]),
      home: const Material(
        child: CineSheet(kicker: 'K', title: 'T', child: Column(children: [SizedBox(height: 180), TextField(key: Key('low')), SizedBox(height: 60)])),
      ),
    ),);
    await t.pump(const Duration(milliseconds: 600));
    await t.showKeyboard(find.byKey(const Key('low')));
    t.view.viewInsets = const FakeViewPadding(bottom: 230);
    for (var k = 0; k < 6; k++) {
      await t.pump(const Duration(milliseconds: 200));
    }
    expect(t.getRect(find.byKey(const Key('low'))).bottom, lessThanOrEqualTo(440 - 230));
  });

  testWidgets('manga: the page field opens above the keyboard', (t) async {
    await pumpReader(t, size: const Size(440, 956), platform: TargetPlatform.iOS);
    await settleReader(t);
    if (!chromeVisible(t)) await tapMenu(t, const Offset(220, 478));
    final bar = find.byType(ReaderFolioBar);
    await t.tap(find.descendant(of: bar, matching: find.bySemanticsLabel(RegExp(r'^Page \d+ of \d+$'))).last);
    await t.pump(const Duration(milliseconds: 100));
    t.view.viewInsets = keyboard;
    await t.pump(const Duration(milliseconds: 400));
    expect(t.getRect(find.descendant(of: bar, matching: find.byType(TextField))).bottom, lessThanOrEqualTo(956 - 336));
    await disposeReader(t);
  });

  testWidgets('novel: the percent field opens above the keyboard', (t) async {
    await pumpNovel(t, size: const Size(440, 956), platform: TargetPlatform.iOS);
    await settleNovel(t);
    await t.tapAt(const Offset(220, 478));
    await settleNovel(t, ms: 500);
    t.view.viewInsets = keyboard;
    await settleNovel(t, ms: 400);
    final next = find.descendant(of: find.byType(NovelBottomBar), matching: find.bySemanticsLabel('Next chapter'));
    expect(t.getRect(next.first).bottom, lessThanOrEqualTo(956 - 336));
    await disposeNovel(t);
  });

  testWidgets('novel: no line of the text starts behind the Island, in either layout', (t) async {
    inset(t, const EdgeInsets.only(top: 62, bottom: 34));
    final rig = await pumpNovel(t, size: const Size(440, 956), platform: TargetPlatform.iOS);
    await settleNovel(t);
    expect(t.getRect(find.byType(NovelInPageHead)).top, greaterThanOrEqualTo(62));
    await rig.settings({'layout': 'paged'});
    await settleNovel(t);
    await t.drag(find.byType(PageView), const Offset(-400, 0));
    await settleNovel(t);
    expect(t.getRect(find.byType(NovelParagraph).first).top, greaterThanOrEqualTo(62));
    // The page still ends above its folio.
    expect(t.getRect(find.byType(NovelParagraph).last).bottom, lessThanOrEqualTo(956 - kNovelFolioBand + 1));
    await disposeNovel(t);
  });

  testWidgets('manga: the series name uses the room beside the chapter number', (t) async {
    inset(t, const EdgeInsets.only(top: 62, bottom: 34));
    await pumpReader(t, size: const Size(440, 956), platform: TargetPlatform.iOS);
    await settleReader(t);
    if (!chromeVisible(t)) await tapMenu(t, const Offset(220, 478));
    final name = find.descendant(of: find.byType(ReaderRunningHead), matching: find.text('TOWER OF DAWN'));
    expect((t.renderObject(find.descendant(of: name, matching: find.byType(RichText))) as RenderParagraph).didExceedMaxLines, isFalse);
    await disposeReader(t);
  });

  testWidgets('sideways, the reader contents panel clears the Island', (t) async {
    inset(t, const EdgeInsets.only(left: 62, right: 62, bottom: 21));
    await pumpReader(t, size: const Size(956, 440), platform: TargetPlatform.iOS);
    await settleReader(t);
    if (!chromeVisible(t)) await tapMenu(t, const Offset(478, 220));
    await t.tap(find.bySemanticsLabel('Contents').first);
    await settleReader(t, ms: 900);
    expect(t.getRect(find.descendant(of: find.byType(ContentsPanel), matching: find.text('CONTENTS'))).left, greaterThanOrEqualTo(62));
    await disposeReader(t);
  });

  testWidgets('a chapter title is cut only when the row is full', (t) async {
    const title = 'The Long Way Down the Well';
    await pumpCine(t, Center(
      child: SizedBox(
        width: 380,
        child: ContentsRow(
          chapter: const SourceChapterSummary(id: 'c', sourceId: 's', seriesId: 'x', title: title, number: 1, pageCount: 0), read: false, percent: null, narrated: false, downloadState: null,
          current: false, selecting: false, selected: false, onTap: () {},
        ),
      ),
    ),);
    expect((t.renderObject(find.descendant(of: find.text(title), matching: find.byType(RichText))) as RenderParagraph).didExceedMaxLines, isFalse);
  });

  test('every number field uses the keyboard that has a return key', () {
    final plain = <String>[];
    for (final f in Directory('lib/skins/cinematic').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      for (final l in f.readAsLinesSync()) {
        if (l.contains('TextInputType.number') && !l.contains('signed: true')) plain.add('${f.path}: ${l.trim()}');
      }
    }
    expect(plain, isEmpty);
  });
}
