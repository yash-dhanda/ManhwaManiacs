import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/core/time/clock.dart';
import 'package:manhwamaniacs/core/time/lock_ticker.dart';

class _FakeTimer implements Timer {
  _FakeTimer(this.after, this._callback);
  final Duration after;
  final void Function() _callback;
  var cancelled = false;
  var fired = false;

  @override
  bool get isActive => !cancelled && !fired;

  @override
  int get tick => fired ? 1 : 0;

  @override
  void cancel() => cancelled = true;

  void fire() {
    if (!isActive) return;
    fired = true;
    _callback();
  }
}

/// A ticker on a clock the test moves and timers the test fires.
class _Rig {
  _Rig([DateTime? start]) : now = start ?? DateTime.utc(2026, 11, 23, 10);
  DateTime now;
  final made = <_FakeTimer>[];

  late final ticker = LockTicker(
    now: () => now,
    timerFactory: (after, cb) {
      final t = _FakeTimer(after, cb);
      made.add(t);
      return t;
    },
  );

  List<_FakeTimer> get live => [for (final t in made) if (t.isActive) t];

  /// Moves the clock and fires the live timer, as the real one would at its time.
  void advanceAndFire(Duration d) {
    now = now.add(d);
    live.single.fire();
  }
}

void main() {
  test('300 locked rows share ONE timer; the last one to leave cancels it', () {
    final rig = _Rig();
    final until = rig.now.add(const Duration(hours: 4, minutes: 12));
    final subs = [for (var i = 0; i < 300; i++) rig.ticker.subscribe(until, () {})];
    expect(rig.ticker.subscriberCount, 300);
    expect(rig.made.length, 1, reason: 'one timer made for 300 subscribers');
    expect(rig.live.length, 1);

    for (final s in subs.take(299)) {
      s.cancel();
    }
    expect(rig.live.length, 1, reason: 'still one row listening');
    subs.last.cancel();
    subs.last.cancel(); // twice is fine
    expect(rig.live, isEmpty);
    expect(rig.ticker.isTicking, isFalse);
    expect(rig.ticker.subscriberCount, 0);
  });

  test('dispose cancels the timer and forgets the subscribers', () {
    final rig = _Rig();
    var ticks = 0;
    rig.ticker.subscribe(rig.now.add(const Duration(hours: 2)), () => ticks++);
    expect(rig.live.length, 1);
    rig.ticker.dispose();
    expect(rig.live, isEmpty);
    expect(rig.made.single.cancelled, isTrue);
    expect(rig.ticker.subscriberCount, 0);
    // A late subscribe on a disposed ticker makes no timer.
    rig.ticker.subscribe(rig.now.add(const Duration(hours: 2)), () => ticks++).cancel();
    expect(rig.made.length, 1);
    expect(ticks, 0);
  });

  test('an instant already past is not registered and makes no timer', () {
    final rig = _Rig();
    rig.ticker.subscribe(rig.now.subtract(const Duration(seconds: 1)), () => fail('past'));
    rig.ticker.subscribe(rig.now, () => fail('now'));
    expect(rig.made, isEmpty);
    expect(rig.ticker.subscriberCount, 0);
  });

  test('the wake is coarse: the minute boundary of the nearest instant, once in the last minute', () {
    expect(LockTicker.nextWake(const Duration(hours: 4, minutes: 12, seconds: 30)), const Duration(seconds: 30));
    expect(LockTicker.nextWake(const Duration(hours: 4, minutes: 12)), const Duration(minutes: 1));
    expect(LockTicker.nextWake(const Duration(minutes: 1, seconds: 1)), const Duration(seconds: 1));
    expect(LockTicker.nextWake(const Duration(seconds: 45)), const Duration(seconds: 45));
    expect(LockTicker.nextWake(const Duration(milliseconds: 3)), LockTicker.kMinWake);
  });

  test('over an hour it wakes once a minute and tells every subscriber; the timer count stays at one live', () {
    final rig = _Rig();
    var a = 0, b = 0;
    final until = rig.now.add(const Duration(hours: 3, seconds: 20));
    rig.ticker.subscribe(until, () => a++);
    rig.ticker.subscribe(until.add(const Duration(minutes: 5)), () => b++);
    expect(rig.live.single.after, const Duration(seconds: 20));

    rig.advanceAndFire(const Duration(seconds: 20));
    expect([a, b], [1, 1]);
    expect(rig.live.single.after, const Duration(minutes: 1));
    rig.advanceAndFire(const Duration(minutes: 1));
    expect([a, b], [2, 2]);
    expect(rig.live.length, 1);
  });

  test('a subscriber whose instant passes is told once, dropped, and the timer stops with the last one', () {
    final rig = _Rig();
    var ticks = 0;
    rig.ticker.subscribe(rig.now.add(const Duration(seconds: 45)), () => ticks++);
    expect(rig.live.single.after, const Duration(seconds: 45));
    rig.advanceAndFire(const Duration(seconds: 45));
    expect(ticks, 1);
    expect(rig.ticker.subscriberCount, 0);
    expect(rig.live, isEmpty);
  });

  test('a nearer instant that arrives later replaces the timer, never adds one', () {
    final rig = _Rig();
    rig.ticker.subscribe(rig.now.add(const Duration(hours: 2)), () {});
    final far = rig.made.single;
    rig.ticker.subscribe(rig.now.add(const Duration(minutes: 5, seconds: 10)), () {});
    expect(rig.made.length, 2);
    expect(far.cancelled, isTrue);
    expect(rig.live.length, 1);
    expect(rig.live.single.after, const Duration(seconds: 10));
  });

  test('the provider builds a ticker on the app clock and disposes it with the scope', () {
    var now = DateTime.utc(2026, 11, 23, 10);
    final container = ProviderContainer(overrides: [clockProvider.overrideWithValue(() => now)]);
    final t = container.read(lockTickerProvider);
    final sub = t.subscribe(now.add(const Duration(hours: 1)), () {});
    expect(t.isTicking, isTrue);
    sub.cancel();
    expect(t.isTicking, isFalse);
    t.subscribe(now.add(const Duration(hours: 1)), () {});
    expect(t.isTicking, isTrue);
    container.dispose();
    expect(t.isTicking, isFalse);
    now = now.add(const Duration(hours: 2));
  });
}
