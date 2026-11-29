import 'package:manhwamaniacs/features/discover_for_me/deck/swipe_geometry.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/swipe_action.dart';
import 'package:manhwamaniacs/features/library/models/world_item.dart';

/// The words of a card that both skins say the same way (each skin sets them in its own type and
/// puts its own voice around them).

SwipeAction actionFor(SwipeDirection d) => switch (d) {
      SwipeDirection.left => SwipeAction.notInterested,
      SwipeDirection.right => SwipeAction.startReading,
      SwipeDirection.up => SwipeAction.alreadyRead,
    };

SwipeDirection directionFor(SwipeAction a) => switch (a) {
      SwipeAction.notInterested => SwipeDirection.left,
      SwipeAction.startReading => SwipeDirection.right,
      SwipeAction.alreadyRead => SwipeDirection.up,
    };

/// The three verdicts as a screen reader and a button say them.
const Map<SwipeDirection, String> kVerdictLabels = {
  SwipeDirection.left: 'Not interested',
  SwipeDirection.right: 'Start reading',
  SwipeDirection.up: 'Already read',
};

/// The word on each stamp, short enough to read at a glance as the card flies: LEFT passes, RIGHT
/// starts reading, UP says it was read already.
const Map<SwipeDirection, String> kStampWords = {
  SwipeDirection.left: 'PASS',
  SwipeDirection.right: 'START',
  SwipeDirection.up: 'READ',
};

/// "On AsuraScans", "On AsuraScans +1", or "Not on your sources".
String availabilityLine(WorldItem item) {
  final first = item.openTarget;
  if (first == null) return 'Not on your sources';
  final more = item.available.length - 1;
  return 'On ${first.sourceName}${more > 0 ? ' +$more' : ''}';
}

const _countries = {'KR': 'Korea', 'JP': 'Japan', 'CN': 'China', 'TW': 'Taiwan'};

/// "Manhwa · Korea · Ongoing"; each part only when the catalogue knows it.
String kindLine(WorldItem item) => [
      item.format,
      if (item.country != null) _countries[item.country!.toUpperCase()] ?? item.country,
      item.status,
    ].whereType<String>().join(' · ');

/// "★ 8.1 · 181 ch"; empty when neither is known.
String statsLine(WorldItem item) => [item.ratingLabel, item.chaptersLabel].whereType<String>().join(' · ');

/// Genres and tags as one run of chips, genres first, without repeats, capped so the card stays calm.
List<String> chipsOf(WorldItem item, {int max = 6}) {
  final seen = <String>{};
  return [
    for (final label in [...item.genres, ...item.tags])
      if (seen.add(label.toLowerCase())) label,
  ].take(max).toList();
}

/// What a screen reader hears on the top card.
String cardLabel(WorldItem item) => [
      item.title,
      kindLine(item),
      statsLine(item),
      availabilityLine(item),
      if (item.why != null) item.why!,
    ].where((s) => s.isNotEmpty).join('. ');

/// The announcement after a verdict, for a screen reader (and the Undo toast's text).
String verdictLine(WorldItem item, SwipeAction action) => switch (action) {
      SwipeAction.notInterested => 'Not interested in ${item.title}',
      SwipeAction.startReading => item.openTarget == null ? 'Saved ${item.title}' : 'Following ${item.title}',
      SwipeAction.alreadyRead => '${item.title} marked as read',
    };

/// The toast after a right swipe on a title none of the reader's sources carry.
const String kNotOnSourcesToast = 'Not on your sources yet — saved';
