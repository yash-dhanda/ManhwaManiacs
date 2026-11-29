import 'package:manhwamaniacs/features/discover_for_me/models/lenient.dart';
import 'package:manhwamaniacs/features/library/models/world_item.dart';

/// The three verdicts on a card (`POST /discover/swipe`).
enum SwipeAction {
  /// Swipe left.
  notInterested('not_interested'),

  /// Swipe right: the title goes to the library when a source carries it.
  startReading('start_reading'),

  /// Swipe up, or the button: the reader has read it elsewhere. A taste signal, not a library entry.
  alreadyRead('already_read');

  const SwipeAction(this.wire);

  /// The value the API takes.
  final String wire;
}

/// One verdict as it goes to the server. The item's genres and tags travel with it so the taste
/// profile learns from the verdict without the server re-resolving the title.
class SwipeRecord {
  const SwipeRecord({required this.anilistId, required this.action, this.genres = const [], this.tags = const []});

  factory SwipeRecord.of(WorldItem item, SwipeAction action) =>
      SwipeRecord(anilistId: item.anilistId, action: action, genres: item.genres, tags: item.tags);

  final int anilistId;
  final SwipeAction action;
  final List<String> genres, tags;

  Map<String, Object?> toJson() => {
        'anilist_id': anilistId,
        'action': action.wire,
        'genres': genres,
        'tags': tags,
      };
}

/// `{"ok": true, "swiped": 42}`, the answer to a swipe and to its undo.
class SwipeAck {
  const SwipeAck({this.ok = true, this.swiped});

  /// Anything but an explicit `false` counts as saved: a 2xx with an odd body is still a saved swipe.
  final bool ok;

  /// How many cards this profile has swiped in all, where the server says.
  final int? swiped;

  factory SwipeAck.fromJson(Map<String, dynamic> json) => SwipeAck(
        ok: json['ok'] != false,
        swiped: leniInt(json['swiped']),
      );
}
