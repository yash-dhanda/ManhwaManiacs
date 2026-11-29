import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/core/error/app_error.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/swipe_action.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/discover_for_me_providers.dart';
import 'package:manhwamaniacs/features/library/providers/device_online_provider.dart';

/// Attempts per operation before the outbox parks it and tells the reader once.
const int kSwipeAttempts = 3;

/// How long to wait before attempt [attempt] + 1 (attempt 1 just failed). Overridden to nothing in tests.
final swipeRetryDelayProvider = Provider<Duration Function(int attempt)>(
  (ref) => (attempt) => Duration(seconds: attempt == 1 ? 2 : 5),
  name: 'swipeRetryDelay',
);

@immutable
class OutboxState {
  const OutboxState({this.pending = 0, this.stalled = false, this.failureSerial = 0});

  /// Operations not yet confirmed by the server.
  final int pending;

  /// The head operation ran out of attempts and is parked; it is retried by the next swipe, the next
  /// flush and the network coming back.
  final bool stalled;

  /// Rises once when the outbox first stalls, and once for every operation the server refused for
  /// good. The screen toasts on a rise.
  final int failureSerial;

  OutboxState copyWith({int? pending, bool? stalled, int? failureSerial}) => OutboxState(
        pending: pending ?? this.pending,
        stalled: stalled ?? this.stalled,
        failureSerial: failureSerial ?? this.failureSerial,
      );
}

sealed class _Op {
  int attempts = 0;
  bool inFlight = false;
}

class _SwipeOp extends _Op {
  _SwipeOp(this.record);
  final SwipeRecord record;
}

class _UndoOp extends _Op {
  _UndoOp(this.anilistId);
  final int anilistId;
}

/// The swipes on their way to the server, in the order they were made.
///
/// A swipe advances the deck at once and is sent from here, so a slow or dead connection never holds
/// a card on screen. The queue is ordered because an Undo has to land after the swipe it takes back,
/// and it is kept by a provider of its own that outlives the screen: leaving Discover for me with
/// swipes still in flight must not drop them. It lives in memory only; swipes still queued when the
/// app is killed are lost, which is the same bargain the other best-effort writes of the app make.
class SwipeOutbox extends Notifier<OutboxState> {
  final List<_Op> _ops = [];
  bool _draining = false, _alive = true;

  @override
  OutboxState build() {
    _alive = true;
    ref.onDispose(() => _alive = false);
    // Whatever is waiting goes out when the network returns; while it is down nothing is attempted,
    // so a long offline stretch costs no failed attempts and no spurious "couldn't save".
    ref.listen<AsyncValue<bool>>(deviceOnlineProvider, (previous, next) {
      if ((next.valueOrNull ?? false) && !(previous?.valueOrNull ?? true)) flush();
    });
    return const OutboxState();
  }

  bool get _online => ref.read(deviceOnlineProvider).valueOrNull ?? true;

  void enqueueSwipe(SwipeRecord record) {
    _ops.add(_SwipeOp(record));
    _publish();
    unawaited(_drain());
  }

  /// Takes back [anilistId]'s swipe. When that swipe has not left yet, both vanish and the server
  /// never hears of either.
  void enqueueUndo(int anilistId) {
    final i = _ops.lastIndexWhere((op) => op is _SwipeOp && op.record.anilistId == anilistId && !op.inFlight);
    if (i >= 0) {
      _ops.removeAt(i);
      _publish();
      return;
    }
    _ops.add(_UndoOp(anilistId));
    _publish();
    unawaited(_drain());
  }

  /// Sends what is waiting, from the head. Safe to call at any time.
  void flush() => unawaited(_drain());

  void _publish({bool? stalled, bool failed = false}) {
    if (!_alive) return;
    state = state.copyWith(
      pending: _ops.length,
      stalled: stalled,
      failureSerial: failed ? state.failureSerial + 1 : null,
    );
  }

  /// A refusal that retrying cannot change (a 4xx other than a timeout, a rate limit or a session
  /// problem): the operation is dropped, so it cannot hold up every swipe behind it.
  bool _permanent(AppError e) =>
      e is ApiError && e.statusCode >= 400 && e.statusCode < 500 && e.statusCode != 401 && e.statusCode != 408 && e.statusCode != 425 && e.statusCode != 429;

  Future<void> _drain() async {
    if (_draining) return;
    _draining = true;
    try {
      while (_alive && _ops.isNotEmpty && _online) {
        final op = _ops.first..inFlight = true;
        final repo = ref.read(discoverForMeRepositoryProvider);
        final result = switch (op) {
          _SwipeOp() => await repo.swipe(op.record),
          _UndoOp() => await repo.undoSwipe(op.anilistId),
        };
        if (!_alive) return;
        op.inFlight = false;
        if (result.isOk && result.value.ok) {
          _ops.remove(op);
          _publish(stalled: false);
          continue;
        }
        if (result.isErr && _permanent(result.error)) {
          _ops.remove(op);
          _publish(failed: true);
          continue;
        }
        op.attempts++;
        if (op.attempts >= kSwipeAttempts) {
          op.attempts = 0;
          // One notice per outage, not one per swipe made while it lasts.
          _publish(stalled: true, failed: !state.stalled);
          return;
        }
        await Future<void>.delayed(ref.read(swipeRetryDelayProvider)(op.attempts));
      }
    } finally {
      _draining = false;
    }
  }
}

final swipeOutboxProvider = NotifierProvider<SwipeOutbox, OutboxState>(SwipeOutbox.new, name: 'swipeOutbox');
