/// The Discover for me payloads. The backend is built apart from the app, so every field is read
/// leniently: a missing key, a null or the wrong type costs one card or one question, never the screen.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/feed_page.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/interview_state.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/question.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/swipe_action.dart';
import 'package:manhwamaniacs/features/library/models/world_item.dart';

Map<String, dynamic> _single() => {
      'id': 'pacing',
      'group': 'Story',
      'prompt': 'How fast should a story move?',
      'kind': 'single',
      'options': [
        {'id': 'slow', 'label': 'Slow burn', 'hint': 'Takes its time'},
        {'id': 'fast', 'label': 'Fast', 'hint': null},
      ],
      'scale': null,
      'max_choices': null,
      'max_text': null,
      'priority': 4,
    };

Map<String, dynamic> _multi() => {
      'id': 'genres',
      'prompt': 'Pick up to two genres',
      'kind': 'multi',
      'options': [
        {'id': 'action', 'label': 'Action'},
        {'id': 'romance', 'label': 'Romance'},
        {'id': 'horror', 'label': 'Horror'},
      ],
      'max_choices': 2,
    };

Map<String, dynamic> _scale() => {
      'id': 'violence',
      'prompt': 'How much violence?',
      'kind': 'scale',
      'options': <dynamic>[],
      'scale': {'min': 1, 'max': 5, 'low': 'Rarely', 'high': 'Lots'},
    };

Map<String, dynamic> _text() => {'id': 'favourites', 'prompt': 'Favourite titles?', 'kind': 'text', 'max_text': 5};

void main() {
  group('Question.tryParse', () {
    test('reads a single question with its hints', () {
      final q = Question.tryParse(_single())!;
      expect(q.id, 'pacing');
      expect(q.group, 'Story');
      expect(q.kind, QuestionKind.single);
      expect(q.options.map((o) => o.id), ['slow', 'fast']);
      expect(q.options.first.hint, 'Takes its time');
      expect(q.options.last.hint, isNull);
      expect(q.priority, 4);
    });

    test('reads the multi cap, the scale and the text limit', () {
      expect(Question.tryParse(_multi())!.maxChoices, 2);
      expect(Question.tryParse(_multi())!.choiceCap, 2);
      final scale = Question.tryParse(_scale())!.scale;
      expect((scale.min, scale.max, scale.low, scale.high), (1, 5, 'Rarely', 'Lots'));
      expect(scale.steps, [1, 2, 3, 4, 5]);
      expect(Question.tryParse(_text())!.maxText, 5);
    });

    test('a question the app cannot show is dropped, not thrown on', () {
      expect(Question.tryParse(null), isNull);
      expect(Question.tryParse('pacing'), isNull);
      expect(Question.tryParse({..._single(), 'id': null}), isNull);
      expect(Question.tryParse({..._single(), 'prompt': '  '}), isNull);
      expect(Question.tryParse({..._single(), 'kind': 'slider'}), isNull);
      expect(Question.tryParse({..._single(), 'kind': 7}), isNull);
      expect(Question.tryParse({..._single(), 'options': <dynamic>[]}), isNull);
      expect(Question.tryParse({..._single(), 'options': null}), isNull);
      expect(Question.tryParse({..._multi(), 'options': 'action'}), isNull);
    });

    test('odd optional fields degrade to their defaults', () {
      final q = Question.tryParse({
        ..._single(),
        'group': 4,
        'priority': 'high',
        'max_choices': 'many',
        'options': [
          {'id': 'slow'},
          {'label': 'No id'},
          'junk',
          {'id': 7, 'label': 'Numeric id'},
        ],
      })!;
      expect(q.group, isNull);
      expect(q.priority, 0);
      expect(q.maxChoices, isNull);
      expect(q.options.map((o) => (o.id, o.label)), [('slow', 'slow')]);
    });

    test('a scale that is absent, reversed or absurd falls back to 1 to 5', () {
      expect(Question.tryParse({..._scale(), 'scale': null})!.scale.steps, [1, 2, 3, 4, 5]);
      expect(Question.tryParse({..._scale(), 'scale': {'min': 5, 'max': 1}})!.scale.steps, [1, 2, 3, 4, 5]);
      expect(Question.tryParse({..._scale(), 'scale': {'min': 0, 'max': 500}})!.scale.max, 5);
      expect(Question.tryParse({..._scale(), 'scale': {'min': '2', 'max': 4.0}})!.scale.steps, [2, 3, 4]);
      expect(Question.tryParse({..._scale(), 'scale': 'wide'})!.scale.max, 5);
    });

    test('a zero or negative cap reads as no cap', () {
      expect(Question.tryParse({..._multi(), 'max_choices': 0})!.maxChoices, isNull);
      expect(Question.tryParse({..._multi(), 'max_choices': 0})!.choiceCap, 3);
      expect(Question.tryParse({..._text(), 'max_text': -1})!.maxText, isNull);
    });

    test('fitAnswer keeps only what the question can hold', () {
      final single = Question.tryParse(_single())!;
      expect(single.fitAnswer('slow'), 'slow');
      expect(single.fitAnswer('gone'), isNull);
      expect(single.fitAnswer(3), isNull);
      final multi = Question.tryParse(_multi())!;
      expect(multi.fitAnswer(['action', 'ghost', 'action', 'romance', 'horror']), ['action', 'romance']);
      expect(multi.fitAnswer('action'), isNull);
      expect(multi.fitAnswer(<String>[]), isNull);
      final scale = Question.tryParse(_scale())!;
      expect(scale.fitAnswer(4), 4);
      expect(scale.fitAnswer('4'), 4);
      expect(scale.fitAnswer(9), isNull);
      final text = Question.tryParse(_text())!;
      expect(text.fitAnswer('  Solo Leveling, Tower of God '), 'Solo Leveling, Tower of God');
      expect(text.fitAnswer('x' * 300), hasLength(kMaxAnswerText));
      expect(text.fitAnswer(['a']), isNull);
    });
  });

  group('InterviewState.fromJson', () {
    Map<String, dynamic> body() => {
          'questions': [_single(), _multi(), _scale(), _text()],
          'answers': {'pacing': 'slow', 'genres': ['action']},
          'skipped': ['violence'],
          'answered': 2,
          'total': 4,
          'next_id': 'favourites',
        };

    test('reads the contract example', () {
      final s = InterviewState.fromJson(body());
      expect(s.questions.map((q) => q.id), ['pacing', 'genres', 'violence', 'favourites']);
      expect(s.answers, {'pacing': 'slow', 'genres': ['action']});
      expect(s.skipped, {'violence'});
      expect((s.answered, s.total, s.nextId), (2, 4, 'favourites'));
      expect(s.isFresh, isFalse);
      expect(s.isDone, isFalse);
      expect(s.resume!.id, 'favourites');
    });

    test('an empty or odd body is an empty interview', () {
      for (final json in [<String, dynamic>{}, {'questions': null, 'answers': null, 'skipped': null}, {'questions': 'x', 'answers': <dynamic>[], 'skipped': 3}]) {
        final s = InterviewState.fromJson(json);
        expect(s.questions, isEmpty);
        expect(s.answers, isEmpty);
        expect(s.isFresh, isTrue);
        expect(s.isDone, isFalse);
        expect(s.resume, isNull);
      }
    });

    test('counts the server omits are worked out from what it sent', () {
      final s = InterviewState.fromJson({...body(), 'answered': null, 'total': 'lots'});
      expect(s.answered, 2);
      expect(s.total, 4);
    });

    test('an answer that no longer fits its question reads as unanswered', () {
      final s = InterviewState.fromJson({...body(), 'answers': {'pacing': 'gone', 'genres': 'action', 'violence': 99}});
      expect(s.answers, isEmpty);
    });

    test('an answer to a question the list lacks is kept as sent', () {
      final s = InterviewState.fromJson({
        ...body(),
        'answers': {'follow_up': 'yes', 'follow_ups': ['a', 'b'], 'depth': 3, 'bad': {'x': 1}, 'empty': ' '},
      });
      expect(s.answers, {'follow_up': 'yes', 'follow_ups': ['a', 'b'], 'depth': 3});
    });

    test('a skipped question that also has an answer counts as answered', () {
      final s = InterviewState.fromJson({...body(), 'skipped': ['pacing', 'violence', 4]});
      expect(s.skipped, {'violence'});
    });

    test('resume ignores a next_id that is answered, unknown or absent', () {
      expect(InterviewState.fromJson({...body(), 'next_id': 'pacing'}).resume!.id, 'favourites');
      expect(InterviewState.fromJson({...body(), 'next_id': 'nope'}).resume!.id, 'favourites');
      expect(InterviewState.fromJson({...body(), 'next_id': null}).resume!.id, 'favourites');
      expect(InterviewState.fromJson({...body(), 'next_id': 7}).resume!.id, 'favourites');
    });

    test('done when every question has an answer or a skip', () {
      final s = InterviewState.fromJson({...body(), 'answers': {'pacing': 'slow', 'genres': ['action'], 'favourites': 'Berserk'}});
      expect(s.isDone, isTrue);
      expect(s.resume, isNull);
      expect(s.openAfter('pacing'), isNull);
    });

    test('openAfter walks the list in order and wraps', () {
      final s = InterviewState.fromJson({...body(), 'answers': <String, dynamic>{}, 'skipped': <String>[]});
      expect(s.openAfter('pacing')!.id, 'genres');
      expect(s.openAfter('favourites')!.id, 'pacing');
      expect(s.openAfter('unknown')!.id, 'pacing');
    });
  });

  group('FeedPage.fromJson', () {
    test('reads the contract example', () {
      final page = FeedPage.fromJson({
        'items': [
          {'anilist_id': 1, 'title': 'One', 'tags': ['Regression']},
          {'anilist_id': 2, 'title': 'Two'},
        ],
        'next_cursor': 'abc',
        'question': _single(),
        'swiped': 41,
        'answered': 7,
        'total': 25,
        'unavailable_reason': null,
      });
      expect(page.items.map((i) => i.title), ['One', 'Two']);
      expect(page.items.first.tags, ['Regression']);
      expect(page.nextCursor, 'abc');
      expect(page.question!.id, 'pacing');
      expect((page.swiped, page.answered, page.total), (41, 7, 25));
      expect(page.unavailableReason, isNull);
    });

    test('a null cursor is the end of the feed', () {
      expect(FeedPage.fromJson({'items': <dynamic>[], 'next_cursor': null}).nextCursor, isNull);
      expect(FeedPage.fromJson({'next_cursor': ''}).nextCursor, isNull);
    });

    test('null, absent and odd fields degrade', () {
      for (final json in [
        <String, dynamic>{},
        {'items': null, 'next_cursor': 4, 'question': 'why', 'swiped': 'many', 'answered': null, 'total': <dynamic>[], 'unavailable_reason': 3},
        {'items': 'cards'},
      ]) {
        final page = FeedPage.fromJson(json);
        expect(page.items, isEmpty);
        expect(page.nextCursor, isNull);
        expect(page.question, isNull);
        expect((page.swiped, page.answered, page.total), (0, 0, 0));
        expect(page.unavailableReason, isNull);
      }
    });

    test('a card that is not an object, or cannot be read, is dropped; an odd one still parses', () {
      final page = FeedPage.fromJson({
        'items': [
          7,
          'x',
          null,
          {'anilist_id': 'seven', 'title': 'Unreadable id'},
          {'title': null, 'genres': 'Action'},
          {'anilist_id': 5, 'title': 'Fine'},
        ],
      });
      expect(page.items.map((i) => (i.anilistId, i.title)), [(0, 'Untitled'), (5, 'Fine')]);
    });

    test('a question the app cannot show is just absent', () {
      expect(FeedPage.fromJson({'question': {..._single(), 'kind': 'dial'}}).question, isNull);
    });

    test('the reason the catalogue is down is kept', () {
      expect(FeedPage.fromJson({'unavailable_reason': 'AniList is down.'}).unavailableReason, 'AniList is down.');
    });
  });

  group('swipes', () {
    test('a record sends the id, the verdict, and the item genres and tags', () {
      const item = WorldItem(title: 'Nano Machine', anilistId: 105398, genres: ['Action'], tags: ['Regression']);
      expect(SwipeRecord.of(item, SwipeAction.startReading).toJson(), {
        'anilist_id': 105398,
        'action': 'start_reading',
        'genres': ['Action'],
        'tags': ['Regression'],
      });
    });

    test('the three verdicts use the wire names', () {
      expect([for (final a in SwipeAction.values) a.wire], ['not_interested', 'start_reading', 'already_read']);
    });

    test('the ack: ok unless the server says otherwise', () {
      expect(SwipeAck.fromJson({'ok': true, 'swiped': 42}).swiped, 42);
      expect(SwipeAck.fromJson({'ok': false}).ok, isFalse);
      expect(SwipeAck.fromJson(const {}).ok, isTrue);
      expect(SwipeAck.fromJson({'ok': null, 'swiped': 'x'}).swiped, isNull);
    });
  });
}
