import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/core/logging/app_logger.dart';
import 'package:manhwamaniacs/features/downloads/models/chapter_identity.dart';
import 'package:manhwamaniacs/features/downloads/models/download_chapter_state.dart';
import 'package:manhwamaniacs/features/downloads/models/saved_chapter.dart';
import 'package:manhwamaniacs/features/downloads/providers/download_switches_provider.dart';
import 'package:manhwamaniacs/features/downloads/providers/downloads_scope.dart';
import 'package:manhwamaniacs/features/downloads/providers/mature_gate_provider.dart';
import 'package:manhwamaniacs/features/downloads/queue/download_queue_controller.dart';
import 'package:manhwamaniacs/features/downloads/services/download_keep_alive.dart';
import 'package:manhwamaniacs/features/downloads/store/downloads_store.dart';
import 'package:manhwamaniacs/features/novels/controllers/narration_controller.dart';

/// How often the lock screen may change, however fast pages land.
const kActivityInterval = Duration(seconds: 3);

/// An unchanged activity is sent again after this many intervals (a minute): iOS marks one it has not heard of as paused.
const kActivityRepeat = 20;

/// How long the app stays alive for chapters it cannot fetch right now (no connection, Wi-Fi only, not open yet).
const kBackgroundWait = Duration(seconds: 60);

/// Whether leaving the app leaves the downloads running: an iPhone with the switch on.
final downloadsRunInBackgroundProvider = Provider<bool>(
  (ref) => ref.watch(downloadKeepAliveProvider) != null && ref.watch(keepDownloadingProvider),
  name: 'downloadsRunInBackground',
);

/// Null where downloads pause in the background. Read once by `DownloadsLifecycleGate`, which reports the app's comings and goings.
final backgroundDownloadsProvider = Provider<BackgroundDownloads?>(
  (ref) {
    final native = ref.watch(downloadKeepAliveProvider);
    if (native == null) return null;
    final background = BackgroundDownloads(ref, native);
    ref.onDispose(background._dispose);
    return background;
  },
  name: 'backgroundDownloads',
);

/// Lets the queue run on while the app is off screen, for as long as iOS really keeps the app alive, and tells the lock screen how
/// far the run is. The queue itself does not change: here it is only decided whether it counts as being in the foreground.
class BackgroundDownloads {
  BackgroundDownloads(this._ref, this._native) : _queue = _ref.read(downloadQueueControllerProvider.notifier) {
    _native.onAlive = _onAlive;
    _queue.working.addListener(_onWorking);
  }

  final Ref _ref;
  final DownloadKeepAlive _native;
  final DownloadQueueController _queue;
  bool _disposed = false;

  /// The app is off screen and the queue was left running.
  bool _away = false;

  /// iOS took the app's time away (a call, another app's sound) while [_away].
  bool _lost = false;
  Timer? _wait;
  ProviderSubscription<String>? _narration;

  Timer? _ticker;
  bool _composing = false;
  int _run = 0;
  int _age = 0;
  DownloadActivity? _shown;

  String? _scope;
  Map<ChapterIdentity, SavedChapter> _rows = const {};
  Set<ChapterIdentity> _left = const {};
  final Set<ChapterIdentity> _saved = {};
  final Set<ChapterIdentity> _failed = {};

  /// The app leaves the screen: true when the queue goes on, false when it must pause as it does without this.
  bool leave(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) return false;
    if (!_away && !(_queue.working.value && _ref.read(downloadsRunInBackgroundProvider))) return false;
    // `hidden` also comes on the way back, so only `paused` starts it.
    if (state == AppLifecycleState.paused && !_away) {
      _away = true;
      _lost = false;
      unawaited(_begin());
    }
    return true;
  }

  Future<void> _begin() async {
    _narration = _ref.listen(narrationControllerProvider.select(_narrationWord), (_, now) => unawaited(_native.narration(now)));
    _onAlive(await _native.begin(_narrationWord(_ref.read(narrationControllerProvider))));
  }

  static String _narrationWord(NarrationState s) => s.isPlaying ? 'playing' : (s.active ? 'paused' : 'none');

  void _onAlive(bool alive) {
    if (_disposed || !_away) return;
    _lost = !alive;
    _queue.setForeground(alive);
    unawaited(_show());
  }

  /// The app is on screen again; the caller restarts the queue.
  void back() {
    _wait?.cancel();
    _wait = null;
    if (!_away) return;
    _release();
    unawaited(_native.end());
  }

  void _release() {
    _away = false;
    _lost = false;
    _narration?.close();
    _narration = null;
  }

  void _onWorking() {
    if (!_queue.working.value) {
      unawaited(_stopped());
      return;
    }
    _wait?.cancel();
    _wait = null;
    _ticker ??= Timer.periodic(kActivityInterval, (_) => _show());
    // The queue announces itself from inside its own listeners; look at it once they are done.
    scheduleMicrotask(_show);
  }

  Future<void> _stopped() async {
    var waiting = false;
    try {
      waiting = (await _pending())?.isNotEmpty ?? false;
    } catch (_) {
      // A store that cannot answer has nothing to wait for.
    }
    if (_disposed || _queue.working.value) return;
    if (_away && _lost) return _show();
    if (_away && waiting && !_ref.read(downloadQueueControllerProvider).isPaused) {
      _wait ??= Timer(kBackgroundWait, _finish);
      return _show();
    }
    await _finish();
  }

  /// Nothing left to do: the lock screen is cleared, and off screen the app is let go with the queue paused.
  Future<void> _finish() async {
    _wait?.cancel();
    _wait = null;
    _ticker?.cancel();
    _ticker = null;
    final away = _away;
    if (away) {
      _release();
      _queue.setForeground(false);
    }
    await _clear();
    if (away && !_away) await _native.end();
  }

  Future<void> _clear() async {
    _run++;
    final shown = _shown != null;
    _shown = null;
    _scope = null;
    _rows = const {};
    _left = const {};
    _saved.clear();
    _failed.clear();
    if (shown) await _native.hide();
  }

  Future<List<SavedChapter>?> _pending() async =>
      _ref.read(downloadsStoreProvider)?.pendingChapters(hideMature: !_ref.read(matureGateOpenProvider));

  Future<void> _show() async {
    if (_disposed || _composing || _ticker == null) return;
    _composing = true;
    final run = _run;
    try {
      if (!_ref.read(downloadsRunInBackgroundProvider)) {
        if (_shown != null) await _clear();
        return;
      }
      final now = await _compose();
      if (_disposed || run != _run || now == null) return;
      _age++;
      if (now == _shown && _age < kActivityRepeat) return;
      _shown = now;
      _age = 0;
      await _native.show(now);
    } catch (error, stackTrace) {
      appLogger.w('download activity failed', error, stackTrace);
    } finally {
      _composing = false;
    }
  }

  Future<DownloadActivity?> _compose() async {
    final store = _ref.read(downloadsStoreProvider);
    if (store == null) return null;
    if (_scope != null && _scope != store.scopeId) {
      // Another profile: nothing of the first one's run may stay on the lock screen.
      await _clear();
      return null;
    }
    _scope = store.scopeId;
    // Read afresh each time: a series can be marked 18+ in the middle of a run.
    await _count(store);
    if (_disposed) return null;
    final state = _ref.read(downloadQueueControllerProvider);
    final total = _saved.length + _failed.length + _left.length;
    if (total == 0) return null;
    var done = (_saved.length + _failed.length).toDouble();
    for (final c in state.live) {
      if (_left.contains(textIdentity(c.identity))) done += c.fraction ?? 0;
    }
    final row = _rows[state.currentChapter] ?? _rows.values.firstOrNull;
    final series = row?.seriesTitle ?? '';
    // Only a series known not to be 18+ is named where anyone can see it.
    final named = row != null && row.mature == false && series.isNotEmpty;
    return (
      title: named ? series : 'Saving chapters',
      chapter: named ? _chapterOf(row) : '',
      done: _saved.length,
      total: total,
      progress: ((done / total).clamp(0.0, 1.0) * 100).floor() / 100,
      paused: _lost || !_queue.working.value,
    );
  }

  static String _chapterOf(SavedChapter row) {
    final n = row.chapterNumber;
    if (n == null) return row.title ?? '';
    return 'Chapter ${n == n.roundToDouble() ? n.toInt() : n}';
  }

  /// A chapter and its narration are two rows and one chapter here.
  Future<void> _count(DownloadsStore store) async {
    final rows = await _pending() ?? const <SavedChapter>[];
    final left = {for (final r in rows) textIdentity(r.identity)};
    for (final id in _left.difference(left)) {
      final state = (await store.getChapter(id))?.state;
      if (state == DownloadChapterState.complete) _saved.add(id);
      if (state == DownloadChapterState.failed) _failed.add(id);
    }
    _saved.removeAll(left);
    _failed.removeAll(left);
    _left = left;
    _rows = {for (final r in rows) r.identity: r};
  }

  void _dispose() {
    _disposed = true;
    _queue.working.removeListener(_onWorking);
    _wait?.cancel();
    _ticker?.cancel();
    if (_shown != null) unawaited(_native.hide());
    if (_away) unawaited(_native.end());
  }
}
