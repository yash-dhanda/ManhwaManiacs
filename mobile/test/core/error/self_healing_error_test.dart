import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/core/error/self_healing_error.dart';

int _failures = 0;

class _Flaky extends StatelessWidget {
  const _Flaky();
  @override
  Widget build(BuildContext context) {
    if (_failures > 0) {
      _failures--;
      throw StateError('flaky');
    }
    return const Text('recovered');
  }
}

void main() {
  late ErrorWidgetBuilder original;

  Future<void> pump(WidgetTester t, Widget child, {required int failures}) async {
    _failures = failures;
    original = ErrorWidget.builder;
    ErrorWidget.builder = (_) => SelfHealingError(
          builder: (_, retry) => GestureDetector(onTap: retry, child: const Text('broken')),
        );
    await t.pumpWidget(MaterialApp(home: child));
  }

  // In the test body: the binding checks the builder before any tearDown runs.
  Future<void> finish(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    ErrorWidget.builder = original;
  }

  testWidgets('a widget that fails once comes back without a word', (t) async {
    await pump(t, const _Flaky(), failures: 1);
    expect(t.takeException(), isA<StateError>());
    expect(find.text('broken'), findsNothing);
    await t.pump(const Duration(milliseconds: 250));
    expect(find.text('recovered'), findsOneWidget);
    await finish(t);
  });

  testWidgets('one that keeps failing says so after two retries, and a tap tries again', (t) async {
    await pump(t, const _Flaky(), failures: 3);
    await t.pump(const Duration(milliseconds: 250));
    expect(find.text('broken'), findsNothing);
    await t.pump(const Duration(milliseconds: 1100));
    await t.pump();
    t.takeException();
    expect(find.text('broken'), findsOneWidget);
    await t.tap(find.text('broken'));
    await t.pump();
    expect(find.text('recovered'), findsOneWidget);
    await finish(t);
  });

  testWidgets('a row a list could not build still ends in the notice', (t) async {
    await pump(
      t,
      ListView.builder(itemCount: 2, itemBuilder: (_, i) => i == 0 ? throw StateError('row') : const Text('second')),
      failures: 0,
    );
    t.takeException();
    await t.pump(const Duration(milliseconds: 250));
    await t.pump(const Duration(milliseconds: 1100));
    await t.pump();
    t.takeException();
    expect(find.text('broken'), findsOneWidget);
    expect(find.text('second'), findsOneWidget);
    await finish(t);
  });

  testWidgets('a broken sliver does not take the rest of the scroll view with it', (t) async {
    await pump(
      t,
      const CustomScrollView(slivers: [SliverToBoxAdapter(child: Text('above')), _Flaky(), SliverToBoxAdapter(child: Text('below'))]),
      failures: 99,
    );
    expect(t.takeException(), isA<StateError>());
    expect(find.text('above'), findsOneWidget);
    expect(find.text('below'), findsOneWidget);
    await finish(t);
  });
}
