import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:manhwamaniacs/features/library/providers/dashboard_providers.dart';
import 'package:manhwamaniacs/features/reading_widget/reading_widget.dart';
import 'package:manhwamaniacs/skins/skins.dart';

/// Fills the "Continue reading" widget and opens its links. Mounted above the router, so it sees a link before the
/// router does (which would take the unknown scheme for a location).
class ReadingWidgetGate extends ConsumerStatefulWidget {
  const ReadingWidgetGate({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<ReadingWidgetGate> createState() => _ReadingWidgetGateState();
}

class _ReadingWidgetGateState extends ConsumerState<ReadingWidgetGate> with WidgetsBindingObserver {
  Timer? _refresh;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ref.listenManual(readingWidgetSyncProvider, (_, __) {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.paused || ref.read(readingWidgetAvailableProvider).valueOrNull != true) return;
    _refresh?.cancel();
    // The readers save the page half a second after it settles; the list is asked for once that has landed.
    _refresh = Timer(const Duration(seconds: 1), () => ref.invalidate(continueReadingProvider));
  }

  @override
  Future<bool> didPushRouteInformation(RouteInformation routeInformation) async {
    final uri = routeInformation.uri;
    if (uri.scheme != kWidgetLinkScheme) return false;
    final to = uri.pathSegments;
    if (to.length == 4 && (to[0] == 'reader' || to[0] == 'novels')) _open(uri, sourceId: to[1], seriesKey: to[2]);
    return true;
  }

  /// `go`, so the router's own guard decides: it keeps the place while the session is restored and sends a signed-out
  /// reader to sign in.
  void _open(Uri uri, {required String sourceId, required String seriesKey}) {
    final router = ref.read(skinRouterProvider);
    final all = router.routerDelegate.currentConfiguration;
    final top = all.isEmpty ? null : all.last;
    final open = (top is ImperativeRouteMatch ? top.matches : all).pathParameters;
    // Already in this series' reader: it stands exactly where the reader stopped.
    if (open['chapterKey'] != null && open['sourceId'] == sourceId && open['seriesKey'] == seriesKey) return;
    router.go(Uri(path: uri.path, query: uri.hasQuery ? uri.query : null).toString());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _refresh?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
