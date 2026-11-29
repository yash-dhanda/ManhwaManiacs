/// `/discover/for-me`: the Discover for me deck. Both skins register it, and both skins' entry
/// points (Picks, Discover, the command palette) navigate to it.
///
/// It is not a [ScreenId] of `contract.g.dart` because the web client has no such screen, and the
/// contract is shared with it: a `ScreenId` would need the same page there (or a web redirect) and a
/// regenerated `contract.generated.ts`. Like the Glass development routes it sits beside the map.
/// The back parent is Picks, the screen both skins reach it from.
const String kDiscoverForMePath = '/discover/for-me';

/// The route's name, for tests and `GoRouterState.name`.
const String kDiscoverForMeName = 'discoverForMe';
