import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Stands in for a widget whose build threw, and rebuilds that widget before saying anything.
///
/// Most build failures are of one frame: a list that changed under its item, a provider read a moment before it had data.
/// Building the same widget again works, so the reader is only told once [retryAfter] has run out. Used by both skins as
/// their `ErrorWidget.builder`.
class SelfHealingError extends StatefulWidget {
  const SelfHealingError({super.key, required this.builder, this.retryAfter = const [Duration(milliseconds: 200), Duration(seconds: 1)]});

  /// What to show when rebuilding did not help. `retry` builds the failed widget once more.
  final Widget Function(BuildContext context, VoidCallback retry) builder;
  final List<Duration> retryAfter;

  @override
  State<SelfHealingError> createState() => _SelfHealingErrorState();
}

class _SelfHealingErrorState extends State<SelfHealingError> {
  int _tried = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _scheduleRetry();
  }

  /// A rebuild that works replaces this element and its timer with it. One that throws again updates this element in
  /// place, so the count carries over.
  void _scheduleRetry() {
    if (_tried >= widget.retryAfter.length) return;
    _timer = Timer(widget.retryAfter[_tried], () {
      setState(() => _tried++);
      _rebuildFailed();
      _scheduleRetry();
    });
  }

  /// This widget sits exactly where the failed one's child would be, so the parent element is the one that threw.
  void _rebuildFailed() {
    if (!mounted) return;
    context.visitAncestorElements((parent) {
      parent.markNeedsBuild();
      return false;
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final waiting = _tried < widget.retryAfter.length;
    final child = waiting ? const SizedBox.shrink() : widget.builder(context, _rebuildFailed);
    return _hostWantsSliver(context) ? SliverToBoxAdapter(child: child) : child;
  }
}

/// Lays the whole app out again. A render object that threw during layout or paint keeps its half-finished state until
/// something marks it dirty, so one bad frame would stay on screen.
void relayoutApp() {
  void visit(RenderObject o) {
    o.markNeedsLayout();
    o.visitChildren(visit);
  }

  RendererBinding.instance.renderViews.forEach(visit);
}

/// Whether the render object above only takes slivers. A box put there throws again, and takes the whole scroll view with it.
bool _hostWantsSliver(BuildContext context) {
  RenderObject? host;
  context.visitAncestorElements((e) {
    if (e is! RenderObjectElement) return true;
    host = e.renderObject;
    return false;
  });
  return host is RenderViewportBase ||
      host is RenderSliverEdgeInsetsPadding ||
      host is RenderProxySliver ||
      host is RenderSliverMainAxisGroup ||
      host is RenderSliverCrossAxisGroup;
}
