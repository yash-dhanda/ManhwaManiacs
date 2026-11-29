import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/core/time/clock.dart';
import 'package:manhwamaniacs/core/time/lock_countdown.dart';
import 'package:manhwamaniacs/core/time/lock_ticker.dart';
import 'package:manhwamaniacs/core/time/locked_until.dart';

/// What one row of a chapter list says about early access, at one moment. Pure: the same instant and clock always give the same
/// answer, and a missing instant, or one that has passed, is an open chapter.
@immutable
class ChapterLockState {
  const ChapterLockState._(this.remaining);

  /// An open chapter.
  const ChapterLockState.open() : remaining = Duration.zero;

  /// The state of a chapter that opens at [lockedUntil] (null: always open) as of [now].
  factory ChapterLockState.at(DateTime? lockedUntil, DateTime now) =>
      isLockedAt(lockedUntil, now) ? ChapterLockState._(lockRemaining(lockedUntil!, now)) : const ChapterLockState.open();

  /// Time left; [Duration.zero] when open.
  final Duration remaining;

  bool get locked => remaining > Duration.zero;

  /// "Opens in 3 h 27 min": the list's wording (the same `compactRemaining` the Updates rows and the old date slot use), or null
  /// when open. A skin may upper-case it.
  String? get opensIn => locked ? 'Opens in ${compactRemaining(remaining)}' : null;

  /// For a screen reader, in words: "Opens in 3 hours 27 minutes" (the sentence the reader's locked screen speaks), or null when open.
  String? get spoken => locked ? LockCountdown.semanticsLabel(remaining) : null;

  @override
  bool operator ==(Object other) => other is ChapterLockState && other.remaining == remaining;

  @override
  int get hashCode => remaining.hashCode;
}

/// Draws one chapter row from its [ChapterLockState] and redraws just that row as the countdown moves.
///
/// While [lockedUntil] is ahead the row listens to the app's one [LockTicker] (so a list holds one timer however many rows are
/// locked, and a locked row that scrolls off screen stops listening: lists build rows lazily). The moment the instant passes
/// [builder] is called with the open state and the row is an ordinary open chapter, with no refetch. No animation: it is text.
///
/// A row with no [lockedUntil] subscribes to nothing and is built exactly once per parent build.
class ChapterLockBuilder extends ConsumerStatefulWidget {
  const ChapterLockBuilder({super.key, required this.lockedUntil, required this.builder});

  final DateTime? lockedUntil;
  final Widget Function(BuildContext context, ChapterLockState lock) builder;

  @override
  ConsumerState<ChapterLockBuilder> createState() => _ChapterLockBuilderState();
}

class _ChapterLockBuilderState extends ConsumerState<ChapterLockBuilder> {
  LockSubscription _sub = const LockSubscription.none();

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(ChapterLockBuilder old) {
    super.didUpdateWidget(old);
    if (old.lockedUntil != widget.lockedUntil) {
      _sub.cancel();
      _subscribe();
    }
  }

  void _subscribe() {
    final until = widget.lockedUntil;
    _sub = until == null
        ? const LockSubscription.none()
        : ref.read(lockTickerProvider).subscribe(until, () {
            if (mounted) setState(() {});
          });
  }

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, ChapterLockState.at(widget.lockedUntil, ref.read(clockProvider)()));
}
