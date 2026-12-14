import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/discover_for_me/deck/swipe_deck.dart';
import 'package:manhwamaniacs/features/discover_for_me/deck/swipe_geometry.dart';

/// A deck of numbered cards in a 400 x 600 box. The host takes the thrown card off, as an owner does.
class _Host extends StatefulWidget {
  const _Host({super.key, this.log, this.controller, this.reduced = false, this.count = 6, this.questionAt, this.armed});
  final List<(int, SwipeDirection)>? log;
  final SwipeDeckController? controller;
  final bool reduced;
  final int count;
  final int? questionAt;
  final List<SwipeDirection?>? armed;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late List<int> items = [for (var i = 1; i <= widget.count; i++) i];
  final List<int> thrown = [];
  final builtBehind = <int>{};

  void bringBack() => setState(() => items = [thrown.removeLast(), ...items]);

  @override
  Widget build(BuildContext context) => Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: MediaQueryData(disableAnimations: widget.reduced),
          child: Center(
            child: SizedBox(
              width: 400,
              height: 600,
              child: SwipeDeck<int>(
                items: items,
                itemKey: (i) => i,
                controller: widget.controller,
                reduceMotion: widget.reduced,
                isSwipeable: (i) => i != widget.questionAt,
                onArmed: widget.armed?.add,
                actionLabels: const {SwipeDirection.left: 'Not interested', SwipeDirection.right: 'Start reading', SwipeDirection.up: 'Already read'},
                cardBuilder: (context, i, top) {
                  if (!top) builtBehind.add(i);
                  return ColoredBox(key: ValueKey('card-$i'), color: Colors.blueGrey, child: Center(child: Text('Card $i')));
                },
                stampBuilder: (context, d) => Text(d.name.toUpperCase()),
                onSwiped: (i, d) {
                  widget.log?.add((i, d));
                  setState(() {
                    items = items.sublist(1);
                    thrown.add(i);
                  });
                },
              ),
            ),
          ),
        ),
      );
}

Finder get _top => find.byKey(const ValueKey('card-1'));

Offset _centre(WidgetTester t, int card) => t.getCenter(find.byKey(ValueKey('card-$card')));

/// The width a card is painted at, scale included (`getSize` is the layout size, which a scale leaves alone).
double _width(WidgetTester t, int card) {
  final f = find.byKey(ValueKey('card-$card'));
  return t.getBottomRight(f).dx - t.getTopLeft(f).dx;
}

void main() {
  group('geometry', () {
    const size = Size(400, 600);
    test('thresholds: 35% of the width sideways, 30% of the height upward', () {
      expect(SwipeGeometry.lean(const Offset(139, 0), size).progress, lessThan(1));
      expect(SwipeGeometry.lean(const Offset(141, 0), size).progress, greaterThan(1));
      expect(SwipeGeometry.lean(const Offset(0, -179), size).progress, lessThan(1));
      expect(SwipeGeometry.lean(const Offset(0, -181), size).progress, greaterThan(1));
      expect(SwipeGeometry.lean(const Offset(0, 300), size).direction, isNull);
      expect(SwipeGeometry.lean(const Offset(-141, 0), size).direction, SwipeDirection.left);
      expect(SwipeGeometry.lean(const Offset(141, -50), size).direction, SwipeDirection.right);
      expect(SwipeGeometry.lean(const Offset(20, -170), size).direction, SwipeDirection.up);
    });

    test('a release commits past the threshold, or by speed in the way it has moved', () {
      expect(SwipeGeometry.commit(const Offset(150, 0), Offset.zero, size), SwipeDirection.right);
      expect(SwipeGeometry.commit(const Offset(100, 0), Offset.zero, size), isNull);
      expect(SwipeGeometry.commit(const Offset(60, 0), const Offset(900, 0), size), SwipeDirection.right);
      expect(SwipeGeometry.commit(const Offset(-60, 0), const Offset(-900, 0), size), SwipeDirection.left);
      expect(SwipeGeometry.commit(const Offset(0, -60), const Offset(0, -900), size), SwipeDirection.up);
      // Fast, but the thumb moved the other way or barely at all: not a verdict.
      expect(SwipeGeometry.commit(const Offset(-60, 0), const Offset(900, 0), size), isNull);
      expect(SwipeGeometry.commit(const Offset(5, 0), const Offset(900, 0), size), isNull);
      expect(SwipeGeometry.commit(const Offset(60, 0), const Offset(300, 0), size), isNull);
      expect(SwipeGeometry.commit(const Offset(0, 60), const Offset(0, 900), size), isNull);
    });

    test('the stamp is absent at rest and full at the threshold', () {
      expect(SwipeGeometry.stampStrength(0), 0);
      expect(SwipeGeometry.stampStrength(0.25), 0);
      expect(SwipeGeometry.stampStrength(0.625), closeTo(0.5, 1e-9));
      expect(SwipeGeometry.stampStrength(1), 1);
      expect(SwipeGeometry.stampStrength(3), 1);
    });
  });

  group('gestures', () {
    testWidgets('a drag past the threshold throws the card in each of the three directions', (t) async {
      for (final (offset, expected) in [
        (const Offset(-200, 0), SwipeDirection.left),
        (const Offset(200, 0), SwipeDirection.right),
        (const Offset(0, -250), SwipeDirection.up),
      ]) {
        final log = <(int, SwipeDirection)>[];
        await t.pumpWidget(_Host(key: UniqueKey(), log: log));
        await t.drag(_top, offset);
        await t.pumpAndSettle();
        expect(log, [(1, expected)], reason: '$expected');
        expect(find.byKey(const ValueKey('card-1')), findsNothing);
        expect(_centre(t, 2), const Offset(400, 300));
      }
    });

    testWidgets('a short drag settles back to the middle and says nothing', (t) async {
      final log = <(int, SwipeDirection)>[];
      await t.pumpWidget(_Host(log: log));
      final rest = _centre(t, 1);
      final g = await t.startGesture(rest);
      await g.moveBy(const Offset(-100, 0));
      await t.pump();
      expect(_centre(t, 1).dx, lessThan(rest.dx - 50));
      await g.up();
      await t.pumpAndSettle();
      expect(log, isEmpty);
      expect(_centre(t, 1), rest);
      expect(find.text('Card 1'), findsOneWidget);
    });

    testWidgets('a short upward drag also settles back', (t) async {
      final log = <(int, SwipeDirection)>[];
      await t.pumpWidget(_Host(log: log));
      await t.drag(_top, const Offset(0, -120));
      await t.pumpAndSettle();
      expect(log, isEmpty);
      expect(_centre(t, 1), const Offset(400, 300));
    });

    testWidgets('a fast fling commits well short of the threshold; a slow one does not', (t) async {
      final log = <(int, SwipeDirection)>[];
      await t.pumpWidget(_Host(log: log));
      await t.fling(_top, const Offset(-60, 0), 200);
      await t.pumpAndSettle();
      expect(log, isEmpty);
      await t.fling(_top, const Offset(-60, 0), 2500);
      await t.pumpAndSettle();
      expect(log, [(1, SwipeDirection.left)]);
      await t.fling(find.byKey(const ValueKey('card-2')), const Offset(0, -60), 2500);
      await t.pumpAndSettle();
      expect(log.last, (2, SwipeDirection.up));
    });

    testWidgets('the card follows the finger, tilts with it, and shows the stamp of the way it leans', (t) async {
      await t.pumpWidget(const _Host());
      expect(find.text('RIGHT'), findsNothing);
      final g = await t.startGesture(const Offset(400, 300));
      await g.moveBy(const Offset(150, 0));
      await t.pump();
      expect(find.text('RIGHT'), findsOneWidget);
      expect(find.text('LEFT'), findsNothing);
      final tilted = t.widget<Transform>(find.ancestor(of: _top, matching: find.byType(Transform)).first);
      expect(tilted.transform.getRotation().entry(0, 1), isNot(0));
      await g.moveBy(const Offset(-300, 0));
      await t.pump();
      expect(find.text('LEFT'), findsOneWidget);
      expect(find.text('RIGHT'), findsNothing);
      await g.up();
      await t.pumpAndSettle();
    });

    testWidgets('the stamp is faint short of the threshold', (t) async {
      await t.pumpWidget(const _Host());
      final g = await t.startGesture(const Offset(400, 300));
      await g.moveBy(const Offset(60, 0));
      await t.pump();
      final opacity = t.widget<Opacity>(find.ancestor(of: find.text('RIGHT'), matching: find.byType(Opacity)).first).opacity;
      expect(opacity, inExclusiveRange(0, 1));
      await g.up();
      await t.pumpAndSettle();
    });

    testWidgets('onArmed fires on crossing the threshold and again on falling back below it', (t) async {
      final armed = <SwipeDirection?>[];
      await t.pumpWidget(_Host(armed: armed));
      final g = await t.startGesture(const Offset(400, 300));
      await g.moveBy(const Offset(100, 0));
      await t.pump();
      expect(armed, isEmpty);
      await g.moveBy(const Offset(60, 0));
      await t.pump();
      expect(armed, [SwipeDirection.right]);
      await g.moveBy(const Offset(-80, 0));
      await t.pump();
      expect(armed, [SwipeDirection.right, null]);
      await g.up();
      await t.pumpAndSettle();
    });

    testWidgets('a card that is not judged by swiping does not drag', (t) async {
      final log = <(int, SwipeDirection)>[];
      await t.pumpWidget(_Host(log: log, questionAt: 1));
      await t.drag(_top, const Offset(-250, 0));
      await t.pumpAndSettle();
      expect(log, isEmpty);
      expect(_centre(t, 1), const Offset(400, 300));
    });

    testWidgets('the cards behind are built, sit lower and smaller, and grow as the top card goes', (t) async {
      await t.pumpWidget(const _Host());
      final tops = t.state<_HostState>(find.byType(_Host));
      expect(tops.builtBehind, {2, 3});
      final second = _width(t, 2);
      final third = _width(t, 3);
      expect(second, greaterThan(third));
      expect(second, lessThan(_width(t, 1) + 0.01));
      final before = _centre(t, 2).dy;
      final g = await t.startGesture(const Offset(400, 300));
      await g.moveBy(const Offset(130, 0));
      await t.pump();
      expect(_centre(t, 2).dy, lessThan(before));
      expect(_width(t, 2), greaterThan(second));
      await g.up();
      await t.pumpAndSettle();
    });
  });

  group('buttons', () {
    testWidgets('the controller throws the top card each way and completes when it has left', (t) async {
      final log = <(int, SwipeDirection)>[];
      final c = SwipeDeckController();
      await t.pumpWidget(_Host(log: log, controller: c));
      expect(c.canSwipe, isTrue);
      var done = false;
      final f = c.swipe(SwipeDirection.right).then((_) => done = true);
      await t.pump();
      expect(log, [(1, SwipeDirection.right)]);
      expect(done, isFalse);
      await t.pumpAndSettle();
      await f;
      expect(done, isTrue);
      unawaited(c.swipe(SwipeDirection.left));
      await t.pumpAndSettle();
      unawaited(c.swipe(SwipeDirection.up));
      await t.pumpAndSettle();
      expect(log.map((e) => e.$2), [SwipeDirection.right, SwipeDirection.left, SwipeDirection.up]);
      expect(log.map((e) => e.$1), [1, 2, 3]);
    });

    testWidgets('while a card is in flight the next throw waits for the controller to be free', (t) async {
      final log = <(int, SwipeDirection)>[];
      final c = SwipeDeckController();
      await t.pumpWidget(_Host(log: log, controller: c));
      unawaited(c.swipe(SwipeDirection.left));
      await t.pump();
      expect(c.canSwipe, isFalse);
      await c.swipe(SwipeDirection.left);
      expect(log, hasLength(1));
      await t.pumpAndSettle();
      expect(c.canSwipe, isTrue);
    });

    testWidgets('a card in flight carries the stamp of its verdict', (t) async {
      final c = SwipeDeckController();
      await t.pumpWidget(_Host(controller: c));
      unawaited(c.swipe(SwipeDirection.up));
      await t.pump(const Duration(milliseconds: 150));
      expect(find.text('UP'), findsOneWidget);
      await t.pumpAndSettle();
      expect(find.text('UP'), findsNothing);
    });

    testWidgets('nothing to throw on an empty deck, or a question on top', (t) async {
      final c = SwipeDeckController();
      await t.pumpWidget(_Host(controller: c, count: 0));
      expect(c.canSwipe, isFalse);
      await c.swipe(SwipeDirection.left);
      final log = <(int, SwipeDirection)>[];
      await t.pumpWidget(_Host(key: UniqueKey(), log: log, controller: c, questionAt: 1));
      expect(c.canSwipe, isFalse);
      await c.swipe(SwipeDirection.left);
      expect(log, isEmpty);
    });
  });

  group('motion', () {
    testWidgets('a thrown card flies off the deck', (t) async {
      final c = SwipeDeckController();
      await t.pumpWidget(_Host(controller: c));
      unawaited(c.swipe(SwipeDirection.left));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(_centre(t, 1).dx, lessThan(0));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('card-1')), findsNothing);
    });

    testWidgets('Reduce Motion: no fling and no tilt, just a fade', (t) async {
      final c = SwipeDeckController();
      await t.pumpWidget(_Host(controller: c, reduced: true));
      final g = await t.startGesture(const Offset(400, 300));
      await g.moveBy(const Offset(60, 0));
      await t.pump();
      // The finger still moves the card, but it does not tilt.
      final held = t.widget<Transform>(find.ancestor(of: _top, matching: find.byType(Transform)).first);
      expect(held.transform.getRotation().entry(0, 1), 0);
      await g.up();
      await t.pumpAndSettle();
      // A snap-back is immediate.
      expect(_centre(t, 1), const Offset(400, 300));
      unawaited(c.swipe(SwipeDirection.right));
      await t.pump();
      await t.pump(const Duration(milliseconds: 80));
      final centre = _centre(t, 1);
      expect(centre, const Offset(400, 300));
      final fade = t.widget<Opacity>(find.ancestor(of: _top, matching: find.byType(Opacity)).first).opacity;
      expect(fade, inExclusiveRange(0, 1));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('card-1')), findsNothing);
    });

    testWidgets('Reduce Motion: a drag past the threshold still commits, and the cards behind do not grow', (t) async {
      final log = <(int, SwipeDirection)>[];
      await t.pumpWidget(_Host(log: log, reduced: true));
      final second = _width(t, 2);
      final g = await t.startGesture(const Offset(400, 300));
      await g.moveBy(const Offset(130, 0));
      await t.pump();
      expect(_width(t, 2), second);
      await g.moveBy(const Offset(40, 0));
      await g.up();
      await t.pumpAndSettle();
      expect(log, [(1, SwipeDirection.right)]);
    });

    testWidgets('a card brought back to the head of the list flies in from the side it left', (t) async {
      final c = SwipeDeckController();
      final log = <(int, SwipeDirection)>[];
      await t.pumpWidget(_Host(log: log, controller: c));
      unawaited(c.swipe(SwipeDirection.left));
      await t.pumpAndSettle();
      t.state<_HostState>(find.byType(_Host)).bringBack();
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      expect(_centre(t, 1).dx, lessThan(400));
      expect(find.byKey(const ValueKey('card-1')), findsOneWidget);
      await t.pumpAndSettle();
      expect(_centre(t, 1), const Offset(400, 300));
      expect(log, hasLength(1));
    });

    testWidgets('Reduce Motion: a card brought back fades in where it belongs', (t) async {
      final c = SwipeDeckController();
      await t.pumpWidget(_Host(controller: c, reduced: true));
      unawaited(c.swipe(SwipeDirection.left));
      await t.pumpAndSettle();
      t.state<_HostState>(find.byType(_Host)).bringBack();
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      expect(_centre(t, 1), const Offset(400, 300));
      final fade = t.widget<Opacity>(find.ancestor(of: _top, matching: find.byType(Opacity)).first).opacity;
      expect(fade, inExclusiveRange(0, 1));
      await t.pumpAndSettle();
    });
  });

  group('semantics', () {
    testWidgets('the top card offers the three verdicts as actions; the cards behind are hidden', (t) async {
      final handle = t.ensureSemantics();
      final log = <(int, SwipeDirection)>[];
      await t.pumpWidget(_Host(log: log));
      final data = t.getSemantics(find.text('Card 1')).getSemanticsData();
      final labels = [
        for (final id in data.customSemanticsActionIds ?? const <int>[]) CustomSemanticsAction.getAction(id)!.label,
      ];
      expect(labels, unorderedEquals(['Not interested', 'Start reading', 'Already read']));
      expect(find.text('Card 2', skipOffstage: false), findsOneWidget);
      expect(find.bySemanticsLabel('Card 2'), findsNothing);
      t.semantics.performAction(find.semantics.byLabel('Card 1'), SemanticsAction.customAction, args: CustomSemanticsAction.getIdentifier(const CustomSemanticsAction(label: 'Start reading')));
      await t.pumpAndSettle();
      expect(log, [(1, SwipeDirection.right)]);
      handle.dispose();
    });
  });
}
