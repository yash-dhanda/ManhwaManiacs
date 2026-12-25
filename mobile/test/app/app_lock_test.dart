import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/app/app_lock_gate.dart';
import 'package:manhwamaniacs/core/platform/app_lock.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_segmented_control.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_switch.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../skins/cinematic/settings/settings_rig.dart' show pumpSettings;

const _channel = MethodChannel('mm/app_lock');

/// The phone: what it answers, what it was asked.
class _Phone {
  String support = 'faceId';
  Object answer = 'ok';
  Completer<String>? pending;
  final calls = <String>[];
  int get asked => calls.where((c) => c == 'authenticate').length;

  Future<Object?> handle(MethodCall call) async {
    calls.add(call.method == 'setCover' ? 'setCover ${call.arguments}' : call.method);
    switch (call.method) {
      case 'support':
        return support;
      case 'authenticate':
        return pending?.future ?? answer;
    }
    return null;
  }
}

class _Rig {
  _Rig(this.t, this.phone);
  final WidgetTester t;
  final _Phone phone;
  DateTime clock = DateTime(2026, 12, 25, 12);
  late AppLock lock;
  int taps = 0;
  final field = FocusNode();
  final navigator = GlobalKey<NavigatorState>();

  Future<void> state(AppLifecycleState s) async {
    t.binding.handleAppLifecycleStateChanged(s);
    await t.pump();
  }

  /// Out of the app for [away], as iOS reports it, and back.
  Future<void> leave(Duration away) async {
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    clock = clock.add(away);
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await t.pump();
    await t.pump();
    await t.pump();
  }
}

void main() {
  Future<_Rig> open(WidgetTester t, {bool enabled = true, int? after, void Function(_Phone)? phone, bool settle = true}) async {
    final p = _Phone();
    phone?.call(p);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, p.handle);
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, null));
    SharedPreferences.setMockInitialValues({AppLock.kEnabledKey: enabled, if (after != null) AppLock.kAfterKey: after});
    final rig = _Rig(t, p);
    rig.lock = AppLock(now: () => rig.clock)..start(await SharedPreferences.getInstance());
    addTearDown(rig.lock.dispose);
    addTearDown(rig.field.dispose);
    await t.pumpWidget(AppLockGate(
      lock: rig.lock,
      child: MaterialApp(
        navigatorKey: rig.navigator,
        home: Scaffold(
          body: Column(children: [
            const Text('secret page'),
            TextField(focusNode: rig.field),
            TextButton(onPressed: () => rig.taps++, child: const Text('secret button')),
          ],),
        ),
      ),
    ),);
    if (settle) {
      await t.pump();
      await t.pump();
    }
    return rig;
  }

  void onIPhone(String name, Future<void> Function(WidgetTester t) body) => testWidgets(name, (t) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        try {
          await body(t);
          await t.pumpWidget(const SizedBox());
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });

  onIPhone('cold start: the very first frame is the lock, and it asks once by itself', (t) async {
    final r = await open(t, settle: false, phone: (p) => p.pending = Completer());
    expect(find.text('secret page'), findsNothing);
    expect(find.text('Unlock'), findsOneWidget);
    await t.pump();
    expect(r.phone.asked, 1);
    r.phone.pending!.complete('ok');
    await t.pump();
    await t.pump();
    expect(find.text('Unlock'), findsNothing);
    expect(find.text('secret page'), findsOneWidget);
  });

  onIPhone('a cancel waits for the button, and the button asks again', (t) async {
    final r = await open(t, phone: (p) => p.answer = 'failed');
    // The Face ID sheet itself makes the app inactive and then active again.
    await r.state(AppLifecycleState.inactive);
    await r.state(AppLifecycleState.resumed);
    await t.pump(const Duration(seconds: 5));
    expect(r.phone.asked, 1, reason: 'no loop');
    expect(r.lock.locked, isTrue);
    r.phone.answer = 'ok';
    await t.tap(find.text('Unlock'));
    await t.pump();
    expect(r.phone.asked, 2);
    expect(find.text('secret page'), findsOneWidget);
  });

  onIPhone('an error from the phone never opens the lock', (t) async {
    final r = await open(t, phone: (p) => p.pending = Completer());
    r.phone.pending!.completeError(PlatformException(code: 'x'));
    await t.pump();
    await t.pump();
    expect(r.lock.locked, isTrue);
  });

  onIPhone('the background: under the chosen time stays open, from it on locks', (t) async {
    final r = await open(t);
    expect(r.lock.locked, isFalse);
    expect(r.lock.after, 60, reason: 'one minute by default');
    r.phone.answer = 'failed';
    await r.leave(const Duration(seconds: 59));
    expect(r.lock.locked, isFalse);
    await r.leave(const Duration(seconds: 60));
    expect(r.lock.locked, isTrue);
    expect(find.text('secret page'), findsNothing);
    expect(r.phone.asked, 2);

    r.phone.answer = 'ok';
    await r.leave(const Duration(seconds: 1));
    expect(r.lock.locked, isFalse, reason: 'shown again after leaving, it asks once again');

    await r.lock.setAfter(300);
    r.phone.answer = 'failed';
    await r.leave(const Duration(minutes: 4));
    expect(r.lock.locked, isFalse);
    await r.leave(const Duration(minutes: 5));
    expect(r.lock.locked, isTrue);
  });

  onIPhone('immediately: any time in the background locks, being inactive never does', (t) async {
    final r = await open(t, after: 0);
    r.phone.answer = 'failed';
    await r.state(AppLifecycleState.inactive);
    r.clock = r.clock.add(const Duration(hours: 1));
    await r.state(AppLifecycleState.resumed);
    expect(r.lock.locked, isFalse);
    await r.leave(Duration.zero);
    expect(r.lock.locked, isTrue);
  });

  onIPhone('setting the clock back does not get past the lock', (t) async {
    final r = await open(t);
    r.phone.answer = 'failed';
    await r.leave(const Duration(hours: -2));
    expect(r.lock.locked, isTrue);
  });

  onIPhone('a passcode sheet that hides the app does not lock again or loop', (t) async {
    final r = await open(t, after: 0, phone: (p) => p.pending = Completer());
    await r.leave(const Duration(seconds: 5));
    expect(r.phone.asked, 1);
    r.phone.pending!.complete('ok');
    await t.pump();
    await t.pump();
    expect(r.lock.locked, isFalse);

    // The same, cancelled, with the answer arriving before the app is back.
    r.phone.pending = Completer();
    unawaited(r.lock.setEnabled(false));
    await t.pump();
    await r.leave(const Duration(seconds: 5));
    expect(r.lock.locked, isTrue);
    r.phone.pending!.complete('failed');
    await t.pump();
    await t.pump();
    expect(r.phone.asked, 2, reason: 'waits for the button');
  });

  onIPhone('a phone that lost its passcode opens', (t) async {
    final r = await open(t, phone: (p) => p
      ..answer = 'none'
      ..support = 'none',);
    expect(r.lock.locked, isFalse);
    expect(find.text('secret page'), findsOneWidget);
  });

  onIPhone('nothing below the lock can be seen, touched, focused or read, a dialog included', (t) async {
    final semantics = t.ensureSemantics();
    final r = await open(t);
    r.field.requestFocus();
    unawaited(showDialog<void>(context: r.navigator.currentContext!, builder: (_) => const AlertDialog(title: Text('secret dialog'))));
    await t.pumpAndSettle();
    expect(find.text('secret dialog'), findsOneWidget);
    final page = t.state(find.byType(Navigator));

    r.phone.answer = 'failed';
    await r.leave(const Duration(minutes: 2));
    for (final s in ['secret page', 'secret dialog', 'secret button']) {
      expect(find.text(s), findsNothing);
      expect(find.text(s, skipOffstage: false), findsOneWidget, reason: 'it is kept, so reading and narration go on');
    }
    final read = <String>[];
    void walk(SemanticsNode n) {
      read.add(n.label);
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(t.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!);
    expect(read.where((l) => l.contains('secret')), isEmpty);
    expect(read.where((l) => l.contains('Unlock')), isNotEmpty);
    r.field.requestFocus();
    await t.pump();
    expect(r.field.hasFocus, isFalse);
    await t.tapAt(const Offset(40, 120));
    expect(r.taps, 0);

    r.phone.answer = 'ok';
    await t.tap(find.text('Unlock'));
    await t.pumpAndSettle();
    expect(find.text('secret dialog'), findsOneWidget);
    expect(t.state(find.byType(Navigator)), same(page));
    semantics.dispose();
  });

  onIPhone('the app switcher cover follows the switch, and goes once the lock page is drawn', (t) async {
    final r = await open(t, enabled: false);
    expect(r.phone.calls, isNot(contains('setCover true')));
    expect(r.lock.locked, isFalse);
    await r.leave(const Duration(hours: 1));
    expect(r.lock.locked, isFalse, reason: 'off');
    r.phone.answer = 'failed';
    expect(await r.lock.setEnabled(true), isFalse);
    expect(r.lock.enabled, isFalse);
    r.phone.answer = 'ok';
    expect(await r.lock.setEnabled(true), isTrue);
    expect(r.phone.calls.last, 'setCover true');
    await r.leave(const Duration(seconds: 5));
    expect(r.phone.calls, contains('uncover'));
    r.phone.answer = 'failed';
    expect(await r.lock.setEnabled(false), isFalse);
    expect(r.lock.enabled, isTrue);
    r.phone.answer = 'ok';
    expect(await r.lock.setEnabled(false), isTrue);
    expect(r.phone.calls.last, 'setCover false');
  });

  testWidgets('off iPhone there is no lock, even with the switch stored', (t) async {
    final r = await open(t);
    expect(r.lock.locked, isFalse);
    expect(r.phone.calls, isEmpty);
    expect(find.text('secret page'), findsOneWidget);
  });

  for (final size in const [Size(440, 956), Size(956, 440)]) {
    onIPhone('the lock page fits ${size.width.round()} wide, at the largest text too', (t) async {
      t.view
        ..devicePixelRatio = 1
        ..physicalSize = size;
      t.platformDispatcher.textScaleFactorTestValue = 3;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearAllTestValues);
      await open(t, phone: (p) => p.answer = 'failed');
      expect(t.takeException(), isNull);
      final button = t.getRect(find.byType(OutlinedButton));
      expect(button.bottom, lessThanOrEqualTo(size.height));
      expect(button.left, greaterThanOrEqualTo(0));
    });
  }

  group('Settings', () {
    Finder toggle(String label) => find.byWidgetPredicate((w) => w is CineSwitch && w.label == label);

    Future<(AppLock, _Phone)> settings(WidgetTester t, {String support = 'faceId', bool enabled = false}) async {
      final p = _Phone()..support = support;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, p.handle);
      addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, null));
      SharedPreferences.setMockInitialValues({AppLock.kEnabledKey: enabled});
      final lock = AppLock()..start(await SharedPreferences.getInstance());
      addTearDown(lock.dispose);
      await pumpSettings(t, path: '/settings/profile', platform: defaultTargetPlatform, more: [appLockProvider.overrideWithValue(lock)], size: const Size(440, 956));
      return (lock, p);
    }

    onIPhone('off by default; a cancelled scan leaves it off, a good one turns it on', (t) async {
      final (lock, phone) = await settings(t);
      final s = toggle('Lock with Face ID');
      expect(t.widget<CineSwitch>(s).value, isFalse);
      await t.ensureVisible(s);
      phone.answer = 'failed';
      await t.tap(s);
      await t.pump(const Duration(seconds: 1));
      expect(lock.enabled, isFalse);
      phone.answer = 'ok';
      await t.tap(s);
      await t.pump(const Duration(seconds: 1));
      expect(lock.enabled, isTrue);
      final after = find.byWidgetPredicate((w) => w is CineSegmentedControl && w.labels.contains('Immediately'));
      expect(t.widget<CineSegmentedControl>(after).index, 1);
      await t.ensureVisible(after);
      await t.tap(find.descendant(of: after, matching: find.textContaining(RegExp('immediately', caseSensitive: false))).first);
      await t.pump(const Duration(seconds: 1));
      expect(lock.after, 0);
    });

    onIPhone('says what the phone has', (t) async {
      await settings(t, support: 'touchId');
      expect(toggle('Lock with Touch ID'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await settings(t, support: 'passcode');
      expect(toggle('Lock with passcode'), findsOneWidget);
    });

    onIPhone('without a passcode it explains that one is needed', (t) async {
      final (lock, phone) = await settings(t, support: 'none');
      expect(find.textContaining('This iPhone has no passcode'), findsOneWidget);
      expect(t.widget<CineSwitch>(toggle('Lock with Face ID')).onChanged, isNull);
      expect(phone.asked, 0);
      expect(lock.enabled, isFalse);
    });

    testWidgets('hidden off iPhone', (t) async {
      await settings(t);
      expect(toggle('Lock with Face ID'), findsNothing);
      expect(find.textContaining('Lock after'), findsNothing);
    });
  });
}
