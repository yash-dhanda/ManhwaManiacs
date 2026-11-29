import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/library/models/known_chapter.dart';
import 'package:manhwamaniacs/features/library/utils/resume_location.dart';
import 'package:manhwamaniacs/features/sources/models/source_chapter_progress.dart';
import 'package:manhwamaniacs/features/sources/models/source_series.dart';
import 'package:manhwamaniacs/features/sources/utils/resume_order.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/feature/feature_data.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/feature/manga/chapters_panel.dart' show queueRequests;
import 'package:manhwamaniacs/skins/glass/screens/series/series_data.dart';

final _now = DateTime.utc(2026, 11, 23, 10);
final _shut = _now.add(const Duration(hours: 4, minutes: 12));

SourceChapterSummary _ch(int n, {DateTime? lockedUntil}) =>
    SourceChapterSummary(id: 'c$n', sourceId: 's', seriesId: 'x', title: 'Chapter $n', number: n.toDouble(), pageCount: 20, lockedUntil: lockedUntil);

SourceChapterProgress _done(int n) => SourceChapterProgress(page: 20, pageCount: 20, completed: true, updatedAt: DateTime.utc(2026, 11, 20, n));

const _series = SourceSeriesSummary(id: 'x', sourceId: 's', title: 'X', chapterCount: 3, genres: [], coverUrl: '');

void main() {
  group('locked_until through the models', () {
    test('the chapter list reads locked_until; a missing, null or malformed value is open', () {
      SourceChapterSummary parse(Map<String, dynamic> extra) => SourceChapterSummary.fromJson({'id': 'c1', 'source_id': 's', 'series_id': 'x', 'title': 'One', 'page_count': 3, ...extra});
      final locked = parse({'locked_until': '2026-11-23T14:15:24Z'});
      expect(locked.lockedUntil, DateTime.utc(2026, 11, 23, 14, 15, 24));
      expect(locked.isLocked(DateTime.utc(2026, 11, 23, 14)), isTrue);
      expect(locked.isLocked(DateTime.utc(2026, 11, 23, 14, 15, 24)), isFalse);
      for (final open in [parse({}), parse({'locked_until': null}), parse({'locked_until': 'soon'})]) {
        expect(open.lockedUntil, isNull);
        expect(open.isLocked(), isFalse);
      }
    });

    test('the cached known-chapter copy round-trips locked_until, and an old copy without it is open', () {
      final c = KnownChapter.fromJson({'key': 'c9', 'number': 9, 'locked_until': '2026-11-23T14:15:24Z'});
      final back = KnownChapter.fromJson(c.toJson());
      expect(back.lockedUntil, DateTime.utc(2026, 11, 23, 14, 15, 24));
      expect(back.isLocked(DateTime.utc(2026, 11, 23)), isTrue);
      final old = KnownChapter.fromJson({'key': 'c8', 'number': 8});
      expect(old.lockedUntil, isNull);
      expect(old.isLocked(), isFalse);
      expect(old.toJson().containsKey('locked_until'), isFalse);
    });
  });

  group('Continue / Read next never lands on a locked chapter', () {
    final order = [_ch(1), _ch(2), _ch(3, lockedUntil: _shut)];

    test('nextUnreadAfter steps over a locked chapter (nothing open after it: null) and takes it once it has opened', () {
      final progress = {'c1': _done(1), 'c2': _done(2)};
      expect(nextUnreadAfter(order, 1, progress, now: _now), isNull);
      expect(nextUnreadAfter(order, 1, progress, now: _shut), 2);
      expect(nextUnreadAfter(order, 0, {'c1': _done(1)}, now: _now), 1);
    });

    test('Glass Continue says caught up instead of pointing at the locked chapter', () {
      final r = seriesResume([_ch(1), _ch(2), _ch(3, lockedUntil: DateTime.now().add(const Duration(hours: 4)))], {'c1': _done(1), 'c2': _done(2)});
      expect(r.caughtUp, isTrue);
      expect(r.chapterKey, isNull);
    });

    test('history Continue skips a locked next chapter and finds the next open one', () {
      final chapters = [_ch(1), _ch(2, lockedUntil: _shut), _ch(3)];
      expect(nextChapterInReadingOrder(chapters, 'c1', now: _now)?.id, 'c3');
      expect(nextChapterInReadingOrder([_ch(1), _ch(2, lockedUntil: _shut)], 'c1', now: _now), isNull);
      expect(nextChapterInReadingOrder([_ch(1), _ch(2, lockedUntil: _shut)], 'c1', now: _shut)?.id, 'c2');
      expect(nextChapterInReadingOrder(chapters, 'nope', now: _now), isNull);
    });
  });

  group('Download and bulk selection leave a locked chapter alone', () {
    final locked = DateTime.now().add(const Duration(hours: 4));
    final chapters = [_ch(1), _ch(2), _ch(3, lockedUntil: locked)];

    test('Glass: the select-mode helpers never see it, and the queue requests omit it', () {
      final d = GlassSeriesData(sourceId: 's', seriesKey: 'x', series: _series, chapters: chapters);
      final rows = selectableChapters(d.readingOrder, const {}, const {});
      expect([for (final r in rows) r.key], ['c1', 'c2']);
      expect([for (final q in seriesQueueRequests(d, chapters)) q.id.chapterKey], ['c1', 'c2']);
      expect(seriesQueueRequests(d, [chapters.last]), isEmpty);
    });

    test('Cinematic: the queue requests omit it too', () {
      final d = FeatureData(sourceId: 's', seriesKey: 'x', series: _series, chapters: chapters);
      expect([for (final q in queueRequests(d, chapters)) q.id.chapterKey], ['c1', 'c2']);
    });

    test('a locked chapter whose instant has passed is an ordinary chapter again', () {
      final opened = _ch(3, lockedUntil: DateTime.now().subtract(const Duration(minutes: 1)));
      final d = GlassSeriesData(sourceId: 's', seriesKey: 'x', series: _series, chapters: [opened]);
      expect(seriesQueueRequests(d, [opened]), hasLength(1));
    });
  });
}
