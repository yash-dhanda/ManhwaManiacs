import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/core/time/clock.dart';
import 'package:manhwamaniacs/core/time/locked_until.dart';

/// Makes the one timer. A test hands in its own to count what is made and cancelled.
typedef LockTimerFactory = Timer Function(Duration after, void Function() callback);

/// A handle on a [LockTicker.subscribe]. Cancelling twice is fine.
class LockSubscription {
  LockSubscription._(this._cancel);
  const LockSubscription.none() : _cancel = null;
  final void Function()? _cancel;
  void cancel() => _cancel?.call();
}

/// One timer for every early-access countdown that is on screen at once.
///
/// A chapter list can hold hundreds of rows and, normally, 0 to 3 locked ones; each locked row on screen [subscribe]s its
/// opening instant here and gets a callback when its text may have changed. There is never more than one live [Timer], and it
/// exists only while someone is subscribed: the last [LockSubscription.cancel] (or [dispose]) cancels it.
///
/// The timer is not periodic. After each wake it is re-armed for the next moment any subscriber's text can change, which is
/// coarse on purpose: the rows read "Opens in 4 h 12 min" (minute granularity, `compactRemaining`), so it wakes on the minute
/// boundary of the NEAREST instant while more than a minute is left, and once, exactly at the instant, for the last minute.
/// An hour away costs one wake a minute, not one a second, and the flip to an open chapter lands when the chapter opens.
///
/// A subscriber whose instant has passed is told once and dropped; one that is already past when it subscribes is not
/// registered at all (its caller draws "open" from the same clock).
class LockTicker {
  LockTicker({required DateTime Function() now, LockTimerFactory? timerFactory})
      : _now = now,
        _make = timerFactory ?? Timer.new;

  final DateTime Function() _now;
  final LockTimerFactory _make;
  final Map<int, ({DateTime until, VoidCallback onTick})> _subs = {};
  var _nextId = 0;
  Timer? _timer;
  DateTime? _timerAt;
  var _disposed = false;

  /// How many countdowns are listening.
  @visibleForTesting
  int get subscriberCount => _subs.length;

  /// Whether the one timer is armed.
  @visibleForTesting
  bool get isTicking => _timer != null;

  /// The shortest a wake is ever asked to wait: a timer that fires a hair before the instant should not spin.
  static const Duration kMinWake = Duration(milliseconds: 50);

  /// How long to sleep when [remaining] is the time left to the nearest instant (never negative).
  static Duration nextWake(Duration remaining) {
    const minute = Duration(minutes: 1);
    final Duration wake;
    if (remaining <= minute) {
      wake = remaining;
    } else {
      final over = remaining.inMicroseconds % minute.inMicroseconds;
      wake = over == 0 ? minute : Duration(microseconds: over);
    }
    return wake < kMinWake ? kMinWake : wake;
  }

  /// Calls [onTick] when the text for [until] may have changed, and once more when the instant passes.
  LockSubscription subscribe(DateTime until, VoidCallback onTick) {
    if (_disposed || !isLockedAt(until, _now())) return const LockSubscription.none();
    final id = _nextId++;
    _subs[id] = (until: until, onTick: onTick);
    _arm();
    return LockSubscription._(() {
      if (_subs.remove(id) != null) _arm();
    });
  }

  void _arm() {
    if (_subs.isEmpty) {
      _timer?.cancel();
      _timer = null;
      _timerAt = null;
      return;
    }
    final now = _now();
    var nearest = _subs.values.first.until;
    for (final s in _subs.values) {
      if (s.until.isBefore(nearest)) nearest = s.until;
    }
    final at = now.add(nextWake(lockRemaining(nearest, now)));
    // A timer already set for the same moment or an earlier one does the job: waking early only re-checks.
    final live = _timer;
    final liveAt = _timerAt;
    if (live != null && liveAt != null && !liveAt.isAfter(at)) return;
    live?.cancel();
    _timerAt = at;
    _timer = _make(at.difference(now), _wake);
  }

  void _wake() {
    _timer = null;
    _timerAt = null;
    if (_disposed) return;
    final now = _now();
    final due = [..._subs.entries];
    // The ones that have opened are told and dropped; the rest are told because their minute may have turned.
    for (final e in due) {
      if (!isLockedAt(e.value.until, now)) _subs.remove(e.key);
    }
    for (final e in due) {
      e.value.onTick();
    }
    _arm();
  }

  /// Cancels the timer and forgets every subscriber.
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _timerAt = null;
    _subs.clear();
  }
}

/// The app's one [LockTicker], on [clockProvider]. It holds no timer until a locked row subscribes and drops it with the last one.
final lockTickerProvider = Provider<LockTicker>((ref) {
  // Read on every use, not watched: a rebuilt provider would drop the rows listening.
  final ticker = LockTicker(now: () => ref.read(clockProvider)());
  ref.onDispose(ticker.dispose);
  return ticker;
}, name: 'lockTicker',);
