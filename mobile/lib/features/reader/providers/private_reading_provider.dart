import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/shared/providers/core_providers.dart';
import 'package:manhwamaniacs/skins/skins.dart' show SkinId, skinIdProvider;

/// Private reading, for this phone and every profile on it, so a profile switch never ends it unseen.
const String kPrivateReadingKey = 'mm.private-reading';

/// True while reading must leave no trace. Every place that records reading asks this one provider.
/// Only Cinematic shows the switch and the mark, so only Cinematic obeys it.
final privateReadingProvider = NotifierProvider<PrivateReading, bool>(PrivateReading.new, name: 'privateReading');

class PrivateReading extends Notifier<bool> {
  final Map<String, double> _scroll = {};

  @override
  bool build() {
    if (ref.watch(skinIdProvider) != SkinId.cinematic) return false;
    try {
      return ref.watch(sharedPrefsProvider).getBool(kPrivateReadingKey) ?? false;
    } catch (_) {
      return false; // no preferences in this tree (a test)
    }
  }

  bool get on => state;

  Future<void> set(bool on) async {
    if (!on) _scroll.clear();
    state = on;
    await ref.read(sharedPrefsProvider).setBool(kPrivateReadingKey, on);
  }

  /// Where the reader was in the chapters of this private sitting. Memory only.
  double? scrollOf(String key) => _scroll[key];
  void keepScroll(String key, double offset) => _scroll[key] = offset;
}
