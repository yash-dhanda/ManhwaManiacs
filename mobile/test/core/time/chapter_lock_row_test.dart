import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/core/time/chapter_lock_row.dart';
import 'package:manhwamaniacs/core/time/clock.dart';
import 'package:manhwamaniacs/core/time/lock_ticker.dart';

final _base = DateTime.utc(2026, 11, 23, 10);

void main() {
  group('ChapterLockState', () {
    test('a future instant is locked and reads "Opens in 4 h 12 min", spoken in words', () {
      final s = ChapterLockState.at(_base.add(const Duration(hours: 4, minutes: 12)), _base);
      expect(s.locked, isTrue);
      expect(s.remaining, const Duration(hours: 4, minutes: 12));
      expect(s.opensIn, 'Opens in 4 h 12 min');
      expect(s.spoken, 'Opens in 4 hours 12 minutes');
    });

    test('minutes only, and the last seconds', () {
      expect(ChapterLockState.at(_base.add(const Duration(minutes: 27)), _base).opensIn, 'Opens in 27 min');
      expect(ChapterLockState.at(_base.add(const Duration(seconds: 20)), _base).opensIn, 'Opens in 1 min');
      expect(ChapterLockState.at(_base.add(const Duration(hours: 2)), _base).opensIn, 'Opens in 2 h');
    });

    test('the instant itself, a past instant and no instant are open: no text, no words', () {
      for (final until in [_base, _base.subtract(const Duration(minutes: 1)), null]) {
        final s = ChapterLockState.at(until, _base);
        expect(s.locked, isFalse, reason: '$until');
        expect(s.opensIn, isNull);
        expect(s.spoken, isNull);
        expect(s, const ChapterLockState.open());
      }
    });

    test('the same chapter flips from locked to open as the clock passes the instant', () {
      final until = _base.add(const Duration(minutes: 10));
      expect(ChapterLockState.at(until, _base.add(const Duration(minutes: 9))).locked, isTrue);
      expect(ChapterLockState.at(until, _base.add(const Duration(minutes: 10))).locked, isFalse);
    });
  });

  group('ChapterLockBuilder', () {
    late DateTime now;
    late Map<String, int> builds;

    Widget app(Widget child) => ProviderScope(
          overrides: [clockProvider.overrideWithValue(() => now)],
          child: Directionality(textDirection: TextDirection.ltr, child: child),
        );

    Widget row(String id, DateTime? until) => ChapterLockBuilder(
          key: ValueKey(id),
          lockedUntil: until,
          builder: (context, lock) {
            builds[id] = (builds[id] ?? 0) + 1;
            return Text('$id:${lock.opensIn ?? 'open'}');
          },
        );

    Future<void> advance(WidgetTester t, Duration d) async {
      now = now.add(d);
      await t.pump(d);
    }

    setUp(() {
      now = _base;
      builds = {};
    });

    testWidgets('only the locked row redraws as time passes; it flips to open at the instant with no parent rebuild', (t) async {
      final until = _base.add(const Duration(hours: 4, minutes: 12));
      await t.pumpWidget(app(Column(children: [row('a', null), row('b', until), row('c', null)])));
      expect(find.text('b:Opens in 4 h 12 min'), findsOneWidget);
      expect(find.text('a:open'), findsOneWidget);
      final before = {...builds};

      await advance(t, const Duration(minutes: 1));
      expect(find.text('b:Opens in 4 h 11 min'), findsOneWidget);
      expect(builds['a'], before['a']);
      expect(builds['c'], before['c']);
      expect(builds['b'], before['b']! + 1);

      await advance(t, const Duration(hours: 4, minutes: 11));
      expect(find.text('b:open'), findsOneWidget);
      expect(find.textContaining('Opens in'), findsNothing);
      // Opened: nothing is listening any more, so no timer is left running.
      final container = ProviderScope.containerOf(t.element(find.byKey(const ValueKey('b'))));
      expect(container.read(lockTickerProvider).isTicking, isFalse);
    });

    testWidgets('three locked rows still share one timer, and scrolling a row away cancels its part of it', (t) async {
      final until = _base.add(const Duration(hours: 1));
      Widget rows(List<String> ids) => app(Column(children: [for (final id in ids) row(id, until)]));
      await t.pumpWidget(rows(['a', 'b', 'c']));
      final container = ProviderScope.containerOf(t.element(find.byKey(const ValueKey('a'))));
      final ticker = container.read(lockTickerProvider);
      expect(ticker.subscriberCount, 3);
      expect(ticker.isTicking, isTrue);

      await t.pumpWidget(rows(['a']));
      expect(ticker.subscriberCount, 1);
      await t.pumpWidget(const SizedBox());
      expect(ticker.subscriberCount, 0);
      expect(ticker.isTicking, isFalse);
    });

    testWidgets('an instant that passed before the row was built draws open and listens to nothing', (t) async {
      await t.pumpWidget(app(row('a', _base.subtract(const Duration(hours: 1)))));
      expect(find.text('a:open'), findsOneWidget);
      final container = ProviderScope.containerOf(t.element(find.byKey(const ValueKey('a'))));
      expect(container.read(lockTickerProvider).isTicking, isFalse);
    });

    testWidgets('a new instant for the same row re-subscribes', (t) async {
      await t.pumpWidget(app(row('a', _base.add(const Duration(hours: 1)))));
      expect(find.text('a:Opens in 1 h'), findsOneWidget);
      await t.pumpWidget(app(row('a', _base.add(const Duration(hours: 2)))));
      expect(find.text('a:Opens in 2 h'), findsOneWidget);
      final container = ProviderScope.containerOf(t.element(find.byKey(const ValueKey('a'))));
      expect(container.read(lockTickerProvider).subscriberCount, 1);
    });
  });
}
