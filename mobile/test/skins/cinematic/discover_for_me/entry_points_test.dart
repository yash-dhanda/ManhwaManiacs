import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manhwamaniacs/features/ai/providers/suggested_tags_provider.dart';
import 'package:manhwamaniacs/shared/providers/repository_providers.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/discover/discover_screen.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/picks/picks_screen.dart';

import '../discover/harness.dart';
import '../picks/picks_test_support.dart';

void main() {
  testWidgets('Picks carries a prominent Discover for me entry under its masthead, and it opens the deck', (t) async {
    await pumpScreen(
      t,
      const PicksScreen(),
      size: const Size(390, 2400),
      extra: [libraryRepositoryProvider.overrideWithValue(PicksLibrary()), aiRepositoryProvider.overrideWithValue(FakeAi())],
    );
    await settle(t);
    expect(find.byKey(const Key('discover-for-me-entry')), findsOneWidget);
    expect(find.text('NEW · DISCOVER FOR ME'), findsOneWidget);
    // Above the Ask block, the first thing under the masthead.
    expect(t.getTopLeft(find.byKey(const Key('discover-for-me-entry'))).dy, lessThan(t.getTopLeft(find.byKey(const Key('ask-field'))).dy));
    await t.tap(find.text('Open the deck'));
    await settle(t);
    expect(find.text('at /discover/for-me'), findsOneWidget);
  });

  testWidgets('Discover\'s idle page leads with the same entry', (t) async {
    await pumpScreen(t, const DiscoverScreen(), ocrOn: false);
    await settle(t);
    expect(find.byKey(const Key('discover-for-me-entry')), findsOneWidget);
    await t.ensureVisible(find.text('Open the deck'));
    await t.tap(find.text('Open the deck'));
    await settle(t);
    expect(find.text('at /discover/for-me'), findsOneWidget);
  });
}
