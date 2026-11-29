import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';
import 'package:manhwamaniacs/features/discover_for_me/deck/swipe_geometry.dart';

export 'package:manhwamaniacs/features/discover_for_me/deck/swipe_geometry.dart' show SwipeDirection;

/// Builds the face of one card. [top] is false for the cards waiting behind it.
typedef SwipeCardBuilder<T> = Widget Function(BuildContext context, T item, bool top);

/// Builds the stamp for [direction] (LEFT, RIGHT, READ). The deck sets its opacity, tilt and place.
typedef SwipeStampBuilder = Widget Function(BuildContext context, SwipeDirection direction);

/// Lets the buttons under the deck throw the top card the way a finger would.
class SwipeDeckController {
  _SwipeDeckState<dynamic>? _state;

  /// Whether a card can be thrown now: there is a swipeable top card and none is mid-throw.
  bool get canSwipe => _state?._canSwipe ?? false;

  /// Throws the top card [direction]; completes when it has left. Does nothing when [canSwipe] is false.
  Future<void> swipe(SwipeDirection direction) => _state?._throw(direction) ?? Future<void>.value();
}

/// A stack of cards the reader throws left, right or up (cinematic and glass share it; the skins
/// supply the card face and the stamp).
///
/// The first of [items] is the top card. The deck never edits the list: a throw calls [onSwiped] and
/// the owner removes the card, so what is on screen is always what the owner holds. A card that comes
/// back to the head of the list after having been thrown (Undo) flies back in from where it left.
///
/// The card follows the finger and tilts with it; a stamp for the way it is leaning fades in as it
/// nears its threshold, and the cards behind grow toward the top as it leaves. Past the threshold,
/// or released at speed, it flies off; short of it, it settles back. With Reduce Motion the card
/// still follows the finger (that is the reader's own movement) but does not tilt, grow or fly: a
/// verdict is a fade.
class SwipeDeck<T> extends StatefulWidget {
  const SwipeDeck({
    super.key,
    required this.items,
    required this.itemKey,
    required this.cardBuilder,
    required this.stampBuilder,
    required this.onSwiped,
    this.controller,
    this.onArmed,
    this.isSwipeable,
    this.reduceMotion = false,
    this.actionLabels = const {},
    this.stackDepth = 3,
  });

  final List<T> items;
  final Object Function(T item) itemKey;
  final SwipeCardBuilder<T> cardBuilder;
  final SwipeStampBuilder stampBuilder;

  /// A verdict was reached, by a drag, a fling or the controller. The owner takes the card off [items].
  final void Function(T item, SwipeDirection direction) onSwiped;
  final SwipeDeckController? controller;

  /// The direction the dragged card has crossed the threshold for, or null when it falls back
  /// below it: the moment for a haptic tick.
  final void Function(SwipeDirection? direction)? onArmed;

  /// False for a card that is not judged by swiping (a follow-up question); it does not drag.
  final bool Function(T item)? isSwipeable;
  final bool reduceMotion;

  /// Screen-reader names for the three verdicts, offered as actions on the top card. A direction
  /// without a label is not offered.
  final Map<SwipeDirection, String> actionLabels;

  /// Cards built at once: the top and those waiting behind it.
  final int stackDepth;

  @override
  State<SwipeDeck<T>> createState() => _SwipeDeckState<T>();
}

class _SwipeDeckState<T> extends State<SwipeDeck<T>> with TickerProviderStateMixin {
  static const _exitDuration = Duration(milliseconds: 240);
  static const _fadeDuration = Duration(milliseconds: 160);
  static const _snapDuration = Duration(milliseconds: 260);
  static const _enterDuration = Duration(milliseconds: 280);

  // Made in initState, not lazily: a deck disposed before it was ever thrown must not create a ticker on the way out.
  late final AnimationController _exitCtl;
  late final AnimationController _settleCtl;

  Size _size = Size.zero;

  /// The top card's offset from rest: the finger's, or the settle animation's.
  Offset _offset = Offset.zero;
  bool _dragging = false;
  SwipeDirection? _armed;

  // The settle animation: from [_settleFrom] to rest, along [_settleCurve]; [_fadeIn] when reduced.
  Offset _settleFrom = Offset.zero;
  Curve _settleCurve = Curves.easeOut;
  bool _fadeIn = false, _settling = false;

  // The card in flight off the deck.
  T? _leaving;
  Object? _leavingKey;
  SwipeDirection? _leavingDirection;
  Offset _exitFrom = Offset.zero, _exitTo = Offset.zero;
  bool _exitFade = false;
  bool _justCommitted = false;

  /// Where each thrown card left, so Undo can fly it back from the same side.
  final Map<Object, SwipeDirection> _exited = {};

  @override
  void initState() {
    super.initState();
    _exitCtl = AnimationController(vsync: this)..addListener(_repaint);
    _settleCtl = AnimationController(vsync: this)
      ..addListener(_settleTick)
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          _settling = false;
          _fadeIn = false;
        }
      });
    widget.controller?._state = this;
  }

  @override
  void didUpdateWidget(SwipeDeck<T> old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      if (old.controller?._state == this) old.controller!._state = null;
      widget.controller?._state = this;
    }
    final before = old.items.isEmpty ? null : old.itemKey(old.items.first);
    final after = widget.items.isEmpty ? null : widget.itemKey(widget.items.first);
    if (before == after) return;
    if (_justCommitted) {
      // The owner took the thrown card off: the next one is at rest.
      _justCommitted = false;
      _stopSettle();
      _offset = Offset.zero;
      return;
    }
    final from = after == null ? null : _exited.remove(after);
    _stopSettle();
    _dragging = false;
    _setArmed(null);
    if (from != null) {
      _finishExit();
      _enter(from);
    } else {
      _offset = Offset.zero;
    }
  }

  @override
  void dispose() {
    if (widget.controller?._state == this) widget.controller!._state = null;
    _exitCtl.dispose();
    _settleCtl.dispose();
    super.dispose();
  }

  bool get _hasSwipeableTop {
    if (widget.items.isEmpty) return false;
    return widget.isSwipeable?.call(widget.items.first) ?? true;
  }

  bool get _canSwipe => _hasSwipeableTop && _leaving == null && !_dragging && _size != Size.zero;

  void _repaint() {
    if (mounted) setState(() {});
  }

  /// Only a running settle moves the card: the controller's value is left at its end afterwards, and
  /// a later tick of it must not drag a card the reader is holding back to rest.
  void _settleTick() {
    if (!mounted || !_settling || _dragging) return;
    final t = _settleCurve.transform(_settleCtl.value);
    setState(() => _offset = _fadeIn ? Offset.zero : Offset.lerp(_settleFrom, Offset.zero, t)!);
  }

  void _stopSettle() {
    _settling = false;
    _settleCtl.stop();
    _settleCtl.value = 0;
    _fadeIn = false;
  }

  void _setArmed(SwipeDirection? d) {
    if (_armed == d) return;
    _armed = d;
    widget.onArmed?.call(d);
  }

  // ── Finger ─────────────────────────────────────────────────────────────────

  void _onPanStart(DragStartDetails d) {
    if (!_hasSwipeableTop) return;
    _stopSettle();
    _dragging = true;
  }

  void _onPanUpdate(DragUpdateDetails d) {
    if (!_dragging) return;
    setState(() => _offset += d.delta);
    final lean = SwipeGeometry.lean(_offset, _size);
    _setArmed(lean.progress >= 1 ? lean.direction : null);
  }

  void _onPanEnd(DragEndDetails d) {
    if (!_dragging) return;
    _dragging = false;
    _setArmed(null);
    final verdict = SwipeGeometry.commit(_offset, d.velocity.pixelsPerSecond, _size);
    if (verdict == null) {
      _snapBack();
    } else {
      _commit(verdict);
    }
  }

  void _onPanCancel() {
    if (!_dragging) return;
    _dragging = false;
    _setArmed(null);
    _snapBack();
  }

  // ── Motion ─────────────────────────────────────────────────────────────────

  void _snapBack() {
    if (widget.reduceMotion || _offset == Offset.zero) {
      setState(() => _offset = Offset.zero);
      return;
    }
    _settleFrom = _offset;
    _settleCurve = Curves.easeOutBack;
    _fadeIn = false;
    _settling = true;
    _settleCtl.duration = _snapDuration;
    unawaited(_settleCtl.forward(from: 0));
  }

  void _enter(SwipeDirection from) {
    if (widget.reduceMotion) {
      _settleFrom = Offset.zero;
      _fadeIn = true;
      _offset = Offset.zero;
      _settleCurve = Curves.easeOut;
      _settleCtl.duration = _fadeDuration;
    } else {
      _settleFrom = SwipeGeometry.exit(from, Offset.zero, _size);
      _offset = _settleFrom;
      _fadeIn = false;
      _settleCurve = Curves.easeOutCubic;
      _settleCtl.duration = _enterDuration;
    }
    _settling = true;
    unawaited(_settleCtl.forward(from: 0));
  }

  /// A card in flight is brought to its end at once, so the next throw has the exit controller to itself.
  void _finishExit() {
    if (_leaving == null) return;
    _exitCtl.stop();
    _leaving = null;
    _leavingKey = null;
    _leavingDirection = null;
  }

  Future<void> _commit(SwipeDirection direction) {
    if (widget.items.isEmpty) return Future<void>.value();
    final item = widget.items.first;
    _finishExit();
    final key = widget.itemKey(item);
    _exited[key] = direction;
    if (_exited.length > 24) _exited.remove(_exited.keys.first);
    _leaving = item;
    _leavingKey = key;
    _leavingDirection = direction;
    _exitFrom = _offset;
    _exitFade = widget.reduceMotion;
    _exitTo = widget.reduceMotion ? _offset : SwipeGeometry.exit(direction, _offset, _size);
    _offset = Offset.zero;
    _stopSettle();
    _justCommitted = true;
    _exitCtl.duration = widget.reduceMotion ? _fadeDuration : _exitDuration;
    final flight = _exitCtl.forward(from: 0).orCancel.then<void>((_) {
      if (!mounted || _leavingKey != key) return;
      setState(() {
        _leaving = null;
        _leavingKey = null;
        _leavingDirection = null;
        _justCommitted = false;
      });
    // Stopped by the next throw, or the deck was disposed: either way the flight is over.
    }).catchError((Object _) {});
    setState(() {});
    widget.onSwiped(item, direction);
    return flight;
  }

  Future<void> _throw(SwipeDirection direction) => _canSwipe ? _commit(direction) : Future<void>.value();

  // ── Build ──────────────────────────────────────────────────────────────────

  Widget _stamp(BuildContext context, SwipeDirection direction, double strength) {
    final align = switch (direction) {
      SwipeDirection.right => Alignment.topLeft,
      SwipeDirection.left => Alignment.topRight,
      SwipeDirection.up => const Alignment(0, -0.55),
    };
    final tilt = switch (direction) {
      SwipeDirection.right => -0.21,
      SwipeDirection.left => 0.21,
      SwipeDirection.up => 0.0,
    };
    return Positioned.fill(
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: Align(
            alignment: align,
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Opacity(opacity: strength, child: Transform.rotate(angle: tilt, child: widget.stampBuilder(context, direction))),
            ),
          ),
        ),
      ),
    );
  }

  Widget _topCard(BuildContext context, T item) {
    final reduced = widget.reduceMotion;
    final lean = SwipeGeometry.lean(_offset, _size);
    final strength = lean.direction == null ? 0.0 : SwipeGeometry.stampStrength(lean.progress);
    final swipeable = widget.isSwipeable?.call(item) ?? true;
    Widget face = Stack(
      fit: StackFit.expand,
      children: [
        widget.cardBuilder(context, item, true),
        if (lean.direction != null && strength > 0) _stamp(context, lean.direction!, strength),
      ],
    );
    if (swipeable) {
      face = MergeSemantics(
        child: Semantics(
          customSemanticsActions: {
            for (final e in widget.actionLabels.entries) CustomSemanticsAction(label: e.value): () => unawaited(_throw(e.key)),
          },
          child: face,
        ),
      );
    }
    final fade = _fadeIn ? Curves.easeOut.transform(_settleCtl.value) : 1.0;
    return Transform.translate(
      offset: _offset,
      child: Transform.rotate(
        angle: reduced ? 0 : SwipeGeometry.tilt(_offset, _size),
        alignment: Alignment.bottomCenter,
        child: Opacity(
          opacity: fade,
          child: swipeable
              ? GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  dragStartBehavior: DragStartBehavior.down,
                  onPanStart: _onPanStart,
                  onPanUpdate: _onPanUpdate,
                  onPanEnd: _onPanEnd,
                  onPanCancel: _onPanCancel,
                  child: face,
                )
              : face,
        ),
      ),
    );
  }

  Widget _leavingCard(BuildContext context, T item) {
    final t = Curves.easeIn.transform(_exitCtl.value);
    final offset = _exitFade ? _exitFrom : Offset.lerp(_exitFrom, _exitTo, t)!;
    final lean = SwipeGeometry.lean(offset, _size);
    // A thrown card always carries the stamp of its verdict; a faded one holds it at full strength.
    final direction = _leavingDirection!;
    final strength = _exitFade || (lean.direction != null && lean.direction != direction)
        ? 1.0
        : (lean.direction == null ? 0.0 : SwipeGeometry.stampStrength(lean.progress));
    return IgnorePointer(
      child: ExcludeSemantics(
        child: Transform.translate(
          offset: offset,
          child: Transform.rotate(
            angle: _exitFade ? 0 : SwipeGeometry.tilt(offset, _size),
            alignment: Alignment.bottomCenter,
            child: Opacity(
              opacity: _exitFade ? 1 - _exitCtl.value : 1,
              child: Stack(fit: StackFit.expand, children: [widget.cardBuilder(context, item, true), _stamp(context, direction, strength)]),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      _size = box.biggest.isFinite ? box.biggest : Size.zero;
      final reduced = widget.reduceMotion;
      final depth = widget.items.length < widget.stackDepth ? widget.items.length : widget.stackDepth;
      final lean = SwipeGeometry.lean(_offset, _size);
      // How far the top card has gone toward leaving, 0 to 1: the ones behind grow to meet it.
      final gone = reduced ? 0.0 : (lean.progress > 1 ? 1.0 : lean.progress);
      final children = <Widget>[];
      for (var i = depth - 1; i >= 0; i--) {
        final item = widget.items[i];
        final key = widget.itemKey(item);
        if (i == 0) {
          children.add(KeyedSubtree(key: ValueKey<Object>(key), child: _topCard(context, item)));
          continue;
        }
        // Each card behind sits a step lower and smaller, and eases one step forward as the top leaves.
        final step = i - gone;
        final scale = 1 - 0.05 * step;
        children.add(
          KeyedSubtree(
            key: ValueKey<Object>(key),
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: Transform.translate(
                  offset: Offset(0, 14 * step),
                  child: Transform.scale(scale: scale, alignment: Alignment.bottomCenter, child: widget.cardBuilder(context, item, false)),
                ),
              ),
            ),
          ),
        );
      }
      final leaving = _leaving;
      if (leaving != null) {
        children.add(KeyedSubtree(key: ValueKey<Object>(('leaving', _leavingKey!)), child: _leavingCard(context, leaving)));
      }
      return Stack(fit: StackFit.expand, clipBehavior: Clip.none, children: children);
    },);
  }
}
