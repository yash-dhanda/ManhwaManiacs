import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What the phone can check its owner with.
enum AppLockSupport { faceId, touchId, passcode, none }

/// The app's own lock (iPhone only): Face ID, Touch ID or the passcode before anything shows.
///
/// It lives outside the `ProviderScope`, so a skin restart neither locks nor unlocks. Only time in
/// the background locks; `inactive` alone (Control Centre, the Face ID sheet) never does.
class AppLock extends ChangeNotifier with WidgetsBindingObserver {
  AppLock({DateTime Function()? now}) : _now = now ?? DateTime.now;

  static const kEnabledKey = 'mm.app-lock';
  static const kAfterKey = 'mm.app-lock.after';

  /// Seconds in the background before it locks: at once, 1 minute, 5 minutes.
  static const afterChoices = [0, 60, 300];

  static const _channel = MethodChannel('mm/app_lock');

  final DateTime Function() _now;
  SharedPreferences? _prefs;
  DateTime? _leftAt;
  bool _asking = false;
  bool _askWhenShown = false;
  bool _askOnReturn = false;

  bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  bool get enabled => supported && (_prefs?.getBool(kEnabledKey) ?? false);

  int get after {
    final v = _prefs?.getInt(kAfterKey);
    return afterChoices.contains(v) ? v! : 60;
  }

  bool get locked => _locked;
  bool _locked = false;

  /// Null until the phone has answered.
  AppLockSupport? get support => _support;
  AppLockSupport? _support;

  /// Reads the switch before the first frame, so a cold start draws the lock and nothing else.
  void start(SharedPreferences prefs) {
    if (!supported) return;
    _prefs = prefs;
    WidgetsBinding.instance.addObserver(this);
    if (enabled) {
      _locked = _askWhenShown = true;
      unawaited(_call('setCover', true));
    }
    unawaited(_readSupport());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        if (_leftAt != null) return;
        _leftAt = _now();
        // The passcode sheet may hide the app: coming back from a cancel there must not ask again.
        _askOnReturn = !_asking;
      case AppLifecycleState.resumed:
        final left = _leftAt;
        _leftAt = null;
        if (left != null && enabled) {
          final away = _now().difference(left);
          // A clock set back while away reads as negative time, which proves nothing: lock.
          if (!_locked && (away.isNegative || away.inSeconds >= after)) {
            _locked = true;
            notifyListeners();
          }
          if (_locked && _askOnReturn) _askWhenShown = true;
        }
        unawaited(_uncover());
        unawaited(_readSupport());
        askOnce();
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  /// The one question the lock page asks by itself. After a cancel it waits for the button.
  void askOnce() {
    final state = WidgetsBinding.instance.lifecycleState;
    if (!_locked || !_askWhenShown || (state != null && state != AppLifecycleState.resumed)) return;
    _askWhenShown = false;
    unawaited(unlock());
  }

  Future<void> unlock() async {
    final answer = await _authenticate('Unlock ManhwaManiacs');
    // A phone that lost its passcode has nothing left to ask for: open, or its owner is out for good.
    if (answer == 'none') _open();
  }

  /// Turns the lock on or off after a successful scan. False when the scan did not succeed.
  Future<bool> setEnabled(bool on) async {
    final answer = await _authenticate(on ? 'Turn on the lock' : 'Turn off the lock');
    if (answer != 'ok' && (on || answer != 'none')) return false;
    await _prefs?.setBool(kEnabledKey, on);
    await _call('setCover', on);
    notifyListeners();
    return true;
  }

  Future<void> setAfter(int seconds) async {
    await _prefs?.setInt(kAfterKey, seconds);
    notifyListeners();
  }

  void _open() {
    _leftAt = null;
    _askWhenShown = false;
    if (!_locked) return;
    _locked = false;
    notifyListeners();
  }

  Future<String?> _authenticate(String reason) async {
    if (_asking) return null;
    _asking = true;
    try {
      final answer = await _channel.invokeMethod<String>('authenticate', reason);
      if (answer == 'ok') _open();
      return answer;
    } on MissingPluginException {
      return 'none';
    } on PlatformException {
      return 'failed';
    } finally {
      _asking = false;
    }
  }

  Future<void> _readSupport() async {
    final name = await _call('support');
    final next = AppLockSupport.values.where((s) => s.name == name).firstOrNull;
    if (next == null || next == _support) return;
    _support = next;
    notifyListeners();
  }

  /// Two frames, so the page under the native cover is the lock and not what was open before.
  Future<void> _uncover() async {
    if (!enabled) return;
    for (var i = 0; i < 2; i++) {
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;
    }
    await _call('uncover');
  }

  Future<Object?> _call(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}

final AppLock appLock = AppLock();

final appLockProvider = Provider<AppLock>((ref) => appLock, name: 'appLock');
