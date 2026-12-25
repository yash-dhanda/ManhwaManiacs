import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What the lock screen and the Dynamic Island show. [progress] is 0..1 over the whole run.
typedef DownloadActivity = ({String title, String chapter, int done, int total, double progress, bool paused});

/// Dart side of `ios/Runner/DownloadKeepAlive.swift`. A missing or failing channel answers "not alive".
class DownloadKeepAlive {
  static const _channel = MethodChannel('mm/download_keep_alive');

  /// iOS stopped (false) or resumed (true) letting the app run since [begin].
  set onAlive(void Function(bool alive) listener) => _channel.setMethodCallHandler((call) async {
        if (call.method == 'alive') listener(call.arguments == true);
      });

  Future<T?> _call<T>(String method, [Object? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Keeps the app running off screen; true when iOS really lets it. [narration] is `playing`, `paused` or `none`: the app's own
  /// voice owns the audio session while it plays.
  Future<bool> begin(String narration) async => await _call<bool>('begin', narration) ?? false;

  Future<void> narration(String now) => _call<void>('narration', now);

  Future<void> end() => _call<void>('end');

  Future<void> show(DownloadActivity a) => _call<void>('show', {
        'title': a.title,
        'chapter': a.chapter,
        'done': a.done,
        'total': a.total,
        'progress': a.progress,
        'paused': a.paused,
      });

  /// Returns once the activity is gone, so the app can be let go after it.
  Future<void> hide() => _call<void>('hide');
}

/// Null everywhere but on an iPhone or iPad: downloads then pause in the background.
final downloadKeepAliveProvider = Provider<DownloadKeepAlive?>(
  (_) => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS ? DownloadKeepAlive() : null,
  name: 'downloadKeepAlive',
);
