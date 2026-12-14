import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';
import 'package:manhwamaniacs/skins/back_parent.dart';
import 'package:manhwamaniacs/skins/discover_for_me_route.dart';
import 'package:manhwamaniacs/skins/skins.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Discover for me sits beside the contract's `ScreenId` map (the web client has no such screen), so
/// the generated enumerations never see it: this is where it is checked.
void main() {
  for (final skin in SkinId.values) {
    test('${skin.name} registers the deck under its name, and Back from it lands on Picks', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final c = ProviderContainer(overrides: [skinIdProvider.overrideWithValue(skin), sharedPrefsProvider.overrideWithValue(prefs)]);
      addTearDown(c.dispose);
      final router = c.read(skinRouterProvider);
      final match = router.configuration.findMatch(Uri.parse(kDiscoverForMePath));
      expect(match.isError, isFalse);
      expect((match.routes.last as GoRoute).name, kDiscoverForMeName);
      final parent = backParentOf(kDiscoverForMePath, glass: skin == SkinId.glass);
      expect(parent, '/library/recommendations');
      expect(router.configuration.findMatch(Uri.parse(parent!)).isError, isFalse);
    });
  }
}
