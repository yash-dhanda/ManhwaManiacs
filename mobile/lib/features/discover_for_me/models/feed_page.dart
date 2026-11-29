import 'package:manhwamaniacs/features/discover_for_me/models/lenient.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/question.dart';
import 'package:manhwamaniacs/features/library/models/world_item.dart';

/// `GET /discover/feed`: the next ten or so cards, and what to slot between them.
class FeedPage {
  const FeedPage({
    this.items = const [],
    this.nextCursor,
    this.question,
    this.swiped = 0,
    this.answered = 0,
    this.total = 0,
    this.unavailableReason,
  });

  final List<WorldItem> items;

  /// Opaque. Null: the candidate space is exhausted.
  final String? nextCursor;

  /// An adaptive follow-up to show after [items], or null.
  final Question? question;
  final int swiped, answered, total;

  /// Set when the catalogue could not be reached; whatever did load still shows.
  final String? unavailableReason;

  factory FeedPage.fromJson(Map<String, dynamic> json) => FeedPage(
        items: _items(json['items']),
        nextCursor: leniText(json['next_cursor']),
        question: Question.tryParse(json['question']),
        swiped: leniInt(json['swiped']) ?? 0,
        answered: leniInt(json['answered']) ?? 0,
        total: leniInt(json['total']) ?? 0,
        unavailableReason: leniText(json['unavailable_reason']),
      );
}

/// A row the card model cannot read (a field of the wrong type) costs that card, not the page.
List<WorldItem> _items(Object? raw) {
  final items = <WorldItem>[];
  for (final json in leniMaps(raw)) {
    try {
      items.add(WorldItem.fromJson(json));
    } catch (_) {
      continue;
    }
  }
  return items;
}
