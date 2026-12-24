import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/core/logging/app_logger.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// Keeps the screen on while anyone holds it. The platform has a single switch, so closing the reader used to be able to
/// let the phone sleep in the middle of a download, and a finished download could have darkened an open reader.
abstract final class KeepAwake {
  static final Set<String> _holders = {};

  static Future<void> set(String holder, {required bool on}) {
    final was = _holders.isNotEmpty;
    on ? _holders.add(holder) : _holders.remove(holder);
    final now = _holders.isNotEmpty;
    // An enable is always sent again: iOS drops the flag by itself in some system screens.
    if (!now && !was) return Future.value();
    if (was && now && !on) return Future.value();
    return now ? WakelockPlus.enable() : WakelockPlus.disable();
  }
}

/// Keeps the device awake while the reader is open.
abstract class ReaderWakelock {
  Future<void> enable();
  Future<void> disable();
}

class PlatformReaderWakelock implements ReaderWakelock {
  @override
  Future<void> enable() => KeepAwake.set('reader', on: true);

  @override
  Future<void> disable() => KeepAwake.set('reader', on: false);
}

final readerWakelockProvider = Provider<ReaderWakelock>(
  (_) => PlatformReaderWakelock(),
  name: 'readerWakelock',
);

/// Called with whether the download queue is working, so the phone does not lock itself halfway through a batch.
final downloadsKeepAwakeProvider = Provider<void Function(bool downloading)>(
  (_) => (downloading) {
    KeepAwake.set('downloads', on: downloading).catchError((Object e) => appLogger.w('keep-awake failed: $e'));
  },
  name: 'downloadsKeepAwake',
);
