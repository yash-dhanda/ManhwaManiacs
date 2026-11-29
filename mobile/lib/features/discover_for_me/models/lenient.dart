// The lenient readers of Discover for me's models, the same rules as `world_item.dart`: a missing
// key, a null or the wrong type degrades to "absent" and never throws. The backend and the app are
// built apart, so a field arriving in an odd shape must cost one card or one question, not the screen.

/// A trimmed non-empty string, or null.
String? leniText(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

/// Non-empty strings of a list; anything else in it is dropped.
List<String> leniStrings(Object? raw) => [
      if (raw is List<dynamic>)
        for (final entry in raw)
          if (leniText(entry) case final text?) text,
    ];

List<Map<String, dynamic>> leniMaps(Object? raw) => [
      if (raw is List<dynamic>)
        for (final entry in raw)
          if (entry is Map<String, dynamic>) entry,
    ];

/// A whole number from an int, a double or a numeric string ("3"); null for anything else.
int? leniInt(Object? raw) {
  if (raw is num) return raw.isFinite ? raw.toInt() : null;
  if (raw is String) return int.tryParse(raw.trim());
  return null;
}
