import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:manhwamaniacs/features/auth/utils/route_guard.dart';
import 'package:manhwamaniacs/features/library/providers/dashboard_providers.dart';
import 'package:manhwamaniacs/features/reading_widget/reading_widget.dart';
import 'package:manhwamaniacs/features/reading_widget/reading_widget_gate.dart';
import 'package:manhwamaniacs/skins/contract.g.dart';
import 'package:manhwamaniacs/skins/skins.dart';

/// A router with the app's own reader patterns and the guard both skins share.
class _App {
  _App(this.auth);
  final ValueNotifier<GateAuth> auth;
  int built = 0;

  late final router = GoRouter(
    refreshListenable: auth,
    redirect: (_, s) => gateRedirect(GateState(setupCompleted: true, auth: auth.value, hasActiveProfile: true), s.uri),
    routes: [
      for (final p in ['/', '/login', kSplashHoldPath]) GoRoute(path: p, builder: (_, s) => Text('at $p', textDirection: TextDirection.ltr)),
      for (final p in [Routes.readerPattern, Routes.novelPattern])
        GoRoute(
          path: p,
          builder: (_, s) {
            built++;
            final q = s.pathParameters;
            return Text('${p.split('/')[1]} ${q['sourceId']} ${q['seriesKey']} ${q['chapterKey']} ${s.uri.queryParameters['page']}', textDirection: TextDirection.ltr);
          },
        ),
    ],
    errorBuilder: (_, s) => Text('not found ${s.uri}', textDirection: TextDirection.ltr),
  );
}

Future<_App> _pump(WidgetTester tester, GateAuth auth, {List<Override> more = const []}) async {
  final app = _App(ValueNotifier(auth));
  addTearDown(app.auth.dispose);
  addTearDown(app.router.dispose);
  await tester.pumpWidget(ProviderScope(
    overrides: [skinRouterProvider.overrideWithValue(app.router), readingWidgetAvailableProvider.overrideWith((ref) async => false), ...more],
    child: MaterialApp.router(routerConfig: app.router, builder: (_, child) => ReadingWidgetGate(child: child!)),
  ),);
  await tester.pumpAndSettle();
  return app;
}

/// The link as the engine hands it over, on a cold start after the first frame.
Future<bool> _tap(WidgetTester tester, String link) async {
  final reply = await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/navigation',
    const JSONMethodCodec().encodeMethodCall(MethodCall('pushRouteInformation', {'location': link, 'state': null})),
    null,
  );
  await tester.pumpAndSettle();
  return const JSONMethodCodec().decodeEnvelope(reply!) as bool;
}

const _manga = 'maniacs:///reader/src/tower%2Fof-dawn/tower%2F12?page=7';

void main() {
  testWidgets('a manga link opens the reader at the saved page', (tester) async {
    await _pump(tester, GateAuth.authenticated);
    expect(await _tap(tester, _manga), isTrue);
    expect(find.text('reader src tower/of-dawn tower/12 7'), findsOneWidget);
  });

  testWidgets('a novel link opens the novel reader', (tester) async {
    await _pump(tester, GateAuth.authenticated);
    await _tap(tester, 'maniacs:///novels/nv/shadow/5?page=60');
    expect(find.text('novels nv shadow 5 60'), findsOneWidget);
  });

  testWidgets('a cold start keeps the place while the session is restored', (tester) async {
    final app = await _pump(tester, GateAuth.unknown);
    await _tap(tester, _manga);
    expect(find.text('at $kSplashHoldPath'), findsOneWidget);
    app.auth.value = GateAuth.authenticated;
    await tester.pumpAndSettle();
    expect(find.text('reader src tower/of-dawn tower/12 7'), findsOneWidget);
  });

  testWidgets('signed out, a link leads to sign in', (tester) async {
    await _pump(tester, GateAuth.unauthenticated);
    await _tap(tester, _manga);
    expect(find.text('at /login'), findsOneWidget);
  });

  testWidgets('a series the app does not know goes to the reader, which says so; any other link only opens the app', (tester) async {
    await _pump(tester, GateAuth.authenticated);
    expect(await _tap(tester, 'maniacs:///settings/security'), isTrue);
    expect(await _tap(tester, 'maniacs:///reader/src'), isTrue);
    expect(find.text('at /'), findsOneWidget);
    await _tap(tester, 'maniacs:///reader/gone/nothing/1');
    expect(find.text('reader gone nothing 1 null'), findsOneWidget);
  });

  testWidgets('a series that is already open stays where it is, however it was opened', (tester) async {
    final app = await _pump(tester, GateAuth.authenticated);
    app.router.push<void>(Routes.reader('src', 'tower/of-dawn', 'tower/13', {'page': 3})).ignore();
    await tester.pumpAndSettle();
    await _tap(tester, _manga);
    expect(find.text('reader src tower/of-dawn tower/13 3'), findsOneWidget);
    await _tap(tester, 'maniacs:///reader/src/other/1');
    expect(find.text('reader src other 1 null'), findsOneWidget);
  });

  testWidgets('going to the background asks for the list again, once the last page is saved', (tester) async {
    var asked = 0;
    await _pump(tester, GateAuth.authenticated, more: [
      readingWidgetAvailableProvider.overrideWith((ref) async => true),
      readingWidgetSyncProvider.overrideWith((ref) => ref.watch(continueReadingProvider)),
      continueReadingProvider.overrideWith((ref) async {
        asked++;
        return const [];
      }),
    ],);
    final container = ProviderScope.containerOf(tester.element(find.byType(ReadingWidgetGate)));
    await container.read(readingWidgetAvailableProvider.future);
    expect(asked, 1);
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump(const Duration(milliseconds: 500));
    expect(asked, 1);
    await tester.pump(const Duration(milliseconds: 600));
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump();
    expect(asked, 2);
  });
}
