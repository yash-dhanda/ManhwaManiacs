import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

/// Sends the errors the app hits to the owner's server (`POST /system/client-errors`).
///
/// "Something broke" used to end on the phone: the cause was in a memory-only log nobody read. Each distinct error is kept
/// once with a count, and the batch goes out a few seconds after the first. Only the type, message, stack and page are sent.
class ErrorReporter {
  ErrorReporter({this.delay = const Duration(seconds: 5), this.capacity = 20});

  final Duration delay;

  /// Distinct errors per batch; the server takes 20.
  final int capacity;

  final Map<String, Map<String, Object>> _pending = {};
  Timer? _timer;

  /// Posts one batch; false (signed out, offline) keeps it for the next one. Null until the app root binds it.
  Future<bool> Function(List<Map<String, Object>> errors)? send;

  /// The page on screen, for the report.
  String Function()? route;

  void record(String source, Object error, StackTrace? stack) {
    if (_isRoutine(source, error)) return;
    final message = '$error';
    final type = error.runtimeType.toString();
    final frames = (stack?.toString() ?? '').split('\n').where((l) => l.trim().isNotEmpty).take(25).join('\n');
    final ref = _hash('$type:$message:${frames.split('\n').take(3).join()}');
    final seen = _pending[ref];
    if (seen != null) {
      seen['count'] = (seen['count']! as int) + 1;
    } else if (_pending.length < capacity) {
      _pending[ref] = {
        'reference': ref,
        'source': _cut(source, 80),
        'type': _cut(type, 120),
        'message': _cut(message, 1000),
        'stack': _cut(frames, 4000),
        'route': _cut(_routeNow(), 300),
        'count': 1,
      };
    }
    _timer ??= Timer(delay, flush);
  }

  /// Sends what is waiting now. Also called when the app comes back, for a batch that failed offline.
  Future<void> flush() async {
    _timer?.cancel();
    _timer = null;
    final post = send;
    if (post == null || _pending.isEmpty) return;
    final batch = _pending.values.toList();
    _pending.clear();
    var sent = false;
    try {
      sent = await post(batch);
    } catch (_) {
      // Reporting must never be the thing that fails. The batch goes back below.
    }
    if (sent) return;
    for (final e in batch) {
      _pending.putIfAbsent(e['reference']! as String, () => e);
    }
  }

  String _routeNow() {
    try {
      return route?.call() ?? '';
    } catch (_) {
      return '';
    }
  }

  /// The system version and the screen size in pixels, which tells an iPhone 17 Pro Max from a small phone.
  static String platformLabel() {
    final screen = PlatformDispatcher.instance.views.firstOrNull?.physicalSize;
    return _cut('${Platform.operatingSystem} ${screen == null ? '' : '${screen.width.round()}x${screen.height.round()} '}${Platform.operatingSystemVersion}', 80);
  }
}

/// The network and the disk fail like this in normal use, and the screens already say so. The same error thrown out of a
/// widget's build is a bug, whatever its type.
bool _isRoutine(String source, Object error) {
  if (source == 'widgets library') return false;
  const routine = {
    'NetworkError', 'TimeoutError', 'ApiError', 'DioException', 'SocketException', 'TimeoutException', 'HttpException', 'HttpExceptionWithStatus',
    'ClientException', 'HandshakeException', 'NetworkImageLoadException', 'PathNotFoundException',
  };
  final type = error.runtimeType.toString().replaceFirst(RegExp('^_+'), '');
  return routine.contains(type);
}

String _cut(String s, int max) => s.length <= max ? s : s.substring(0, max);

String _hash(String text) {
  var h = 0x811C9DC5;
  for (final u in text.codeUnits) {
    h = ((h ^ u) * 0x01000193) & 0xFFFFFFFF;
  }
  return h.toRadixString(16).padLeft(8, '0');
}

final ErrorReporter appErrorReporter = ErrorReporter();

/// Hooks the framework's and the platform's error channels, keeping what was installed. Called once, before `runApp`; a skin's
/// own hooks go on top and call down to these.
void installErrorReporting() {
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    if (!details.silent) appErrorReporter.record(details.library ?? 'flutter', details.exception, details.stack);
    previous?.call(details);
  };
  final previousDispatcher = PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (error, stack) {
    appErrorReporter.record('async', error, stack);
    return previousDispatcher?.call(error, stack) ?? true;
  };
}
