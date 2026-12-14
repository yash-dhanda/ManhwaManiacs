import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/discover_for_me/deck/discover_labels.dart';
import 'package:manhwamaniacs/features/discover_for_me/deck/question_input.dart';
import 'package:manhwamaniacs/features/discover_for_me/deck/swipe_geometry.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/question.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/swipe_action.dart';
import 'package:manhwamaniacs/features/library/models/world_item.dart';

import 'discover_fakes.dart';

void main() {
  group('QuestionDraft', () {
    test('single: a pick is the value; the draft starts from the answer already given', () {
      final q = singleQuestion('pacing');
      expect(QuestionDraft(q).value, isNull);
      expect(QuestionDraft(q).canSubmit, isFalse);
      expect((QuestionDraft(q)..pick('b')).value, 'b');
      final prefilled = QuestionDraft(q, 'c');
      expect(prefilled.isChosen('c'), isTrue);
      expect(prefilled.isChosen('a'), isFalse);
    });

    test('multi: the cap closes the other chips, and a chosen one can always come off', () {
      final d = QuestionDraft(multiQuestion('genres'));
      expect(d.toggle('x'), isTrue);
      expect(d.toggle('y'), isTrue);
      expect(d.canToggle('z'), isFalse);
      expect(d.toggle('z'), isFalse);
      expect(d.value, ['x', 'y']);
      expect(d.canToggle('x'), isTrue);
      expect(d.toggle('x'), isTrue);
      expect(d.canToggle('z'), isTrue);
      expect(d.value, ['y']);
      d.toggle('y');
      expect(d.value, isNull);
    });

    test('multi without a cap lets every option through', () {
      final q = Question(id: 'm', prompt: 'p', kind: QuestionKind.multi, options: [for (final id in ['a', 'b', 'c']) QuestionOption(id: id, label: id)]);
      final d = QuestionDraft(q);
      expect([d.toggle('a'), d.toggle('b'), d.toggle('c')], [true, true, true]);
    });

    test('scale: the picked step', () {
      final d = QuestionDraft(scaleQuestion('v'));
      expect(d.canSubmit, isFalse);
      d.setScale(4);
      expect(d.value, 4);
      expect(QuestionDraft(scaleQuestion('v'), 2).scale, 2);
    });

    test('text: comma-separated titles, tidied, within the limit and 200 characters', () {
      final d = QuestionDraft(textQuestion('t'));
      expect(d.canSubmit, isFalse);
      d.setText(' Solo Leveling ,, Tower of God, ');
      expect(d.titles, ['Solo Leveling', 'Tower of God']);
      expect(d.value, 'Solo Leveling, Tower of God');
      d.setText('a, b, c, d, e, f');
      expect(d.overLimit, isTrue);
      expect(d.value, isNull);
      d.setText('a, b, c, d, e');
      expect(d.overLimit, isFalse);
      d.setText(List.filled(40, 'abcdefgh').join(', '));
      expect(d.value, isNull);
      d.setText('x' * 300);
      expect((d.value! as String).length, kMaxAnswerText);
    });

    test('hints say how to answer', () {
      expect(questionHint(singleQuestion('p')), isNull);
      expect(questionHint(multiQuestion('g')), 'Choose up to 2');
      expect(questionHint(textQuestion('t')), 'Up to 5 titles, separated by commas');
      expect(questionHint(scaleQuestion('s')), isNull);
    });
  });

  group('card words', () {
    final item = card(7, on: const [asuraSource, WorldAvailability(sourceId: 'm', sourceName: 'MangaDex', seriesKey: 'k')]);

    test('where it can be read', () {
      expect(availabilityLine(item), 'On AsuraScans +1');
      expect(availabilityLine(card(7, on: const [asuraSource])), 'On AsuraScans');
      expect(availabilityLine(card(7)), 'Not on your sources');
    });

    test('kind, stats and chips leave out what is unknown, and chips do not repeat', () {
      expect(kindLine(item), 'Manhwa · Korea · Ongoing');
      expect(kindLine(const WorldItem(title: 'x', format: 'Manga', country: 'XX')), 'Manga · XX');
      expect(kindLine(const WorldItem(title: 'x')), '');
      expect(statsLine(item), '★ 8.1 · 107 ch');
      expect(statsLine(const WorldItem(title: 'x')), '');
      expect(chipsOf(const WorldItem(title: 'x', genres: ['Action', 'Drama'], tags: ['action', 'Regression'])), ['Action', 'Drama', 'Regression']);
      expect(chipsOf(const WorldItem(title: 'x', genres: ['a', 'b', 'c'], tags: ['d', 'e', 'f', 'g']), max: 4), ['a', 'b', 'c', 'd']);
    });

    test('what a screen reader hears and what is announced after a verdict', () {
      expect(cardLabel(item), startsWith('Title 7. Manhwa · Korea · Ongoing. ★ 8.1 · 107 ch. On AsuraScans +1'));
      expect(cardLabel(card(7, why: 'Slow and political.')), endsWith('Not on your sources. Slow and political.'));
      expect(verdictLine(item, SwipeAction.notInterested), 'Not interested in Title 7');
      expect(verdictLine(item, SwipeAction.startReading), 'Following Title 7');
      expect(verdictLine(card(7), SwipeAction.startReading), 'Saved Title 7');
      expect(verdictLine(item, SwipeAction.alreadyRead), 'Title 7 marked as read');
    });

    test('directions and verdicts map both ways', () {
      for (final d in SwipeDirection.values) {
        expect(directionFor(actionFor(d)), d);
      }
      expect(kVerdictLabels.keys, SwipeDirection.values);
      expect(kStampWords.keys, SwipeDirection.values);
    });
  });
}
