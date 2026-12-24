import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/settings/providers/settings_provider.dart';
import 'package:manhwamaniacs/features/updates/providers/unread_count_provider.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';
import 'package:manhwamaniacs/skins/cinematic/app_frame.dart';
import 'package:manhwamaniacs/skins/cinematic/cinematic_skin.dart';
import 'package:manhwamaniacs/skins/skins.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/test_overrides.dart';

/// The real count polls on a timer.
class _Unread extends UnreadCountNotifier {
  @override
  int build() => 0;
}

void main() {
  // On a phone the first build runs from a timer, outside any frame, and the router reports its first route in the
  // middle of it. `pumpWidget` builds inside a frame, so it never showed the error that threw.
  testWidgets('the first build of the app takes the first route without an error', (t) async {
    SharedPreferences.setMockInitialValues(testPrefsDefaults());
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(overrides: [
      sharedPrefsProvider.overrideWithValue(prefs),
      skinIdProvider.overrideWithValue(SkinId.cinematic),
      authenticatedAuthOverride(),
      activeProfileOverride(),
      profileSessionReadyOverride(),
      setupCompletedProvider.overrideWithValue(true),
      tonightIdleOverride(),
      ...shelfIdleOverrides(),
      ...noDownloadsStoreOverrides(),
      unreadNotificationCountProvider.overrideWith(_Unread.new),
      newChaptersBannerProvider.overrideWith((ref) async => null),
    ],);
    addTearDown(c.dispose);
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.binding
      ..attachRootWidget(t.binding.wrapWithDefaultView(UncontrolledProviderScope(
        container: c,
        child: MaterialApp.router(
          theme: CinematicSkin.baseTheme,
          routerConfig: c.read(skinRouterProvider),
          builder: (context, child) => CineAppFrame(splash: false, child: child!),
        ),
      ),),)
      ..buildOwner!.buildScope(t.binding.rootElement!);
    expect(t.takeException(), isNull);
    await t.pumpAndSettle();
    expect(find.byType(CineAppFrame), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump(const Duration(seconds: 15));
  });
}
