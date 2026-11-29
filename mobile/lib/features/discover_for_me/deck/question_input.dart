import 'package:manhwamaniacs/features/discover_for_me/models/question.dart';

/// The answer being composed to one [Question], before it is sent: what the chips, the scale and the
/// field hold, and whether it may go. Skin-free, so Cinematic and Glass enforce the same rules.
class QuestionDraft {
  QuestionDraft(this.question, [Object? initial]) {
    switch (question.kind) {
      case QuestionKind.single:
        _single = initial is String ? initial : null;
      case QuestionKind.multi:
        _multi = [if (initial is List<dynamic>) ...initial.whereType<String>()];
      case QuestionKind.scale:
        _scale = initial is int ? initial : null;
      case QuestionKind.text:
        _text = initial is String ? initial : '';
    }
  }

  final Question question;
  String? _single;
  List<String> _multi = [];
  int? _scale;
  String _text = '';

  String? get single => _single;
  List<String> get multi => List.unmodifiable(_multi);
  int? get scale => _scale;
  String get text => _text;

  void pick(String id) => _single = id;

  bool isChosen(String id) => question.kind == QuestionKind.single ? _single == id : _multi.contains(id);

  /// Whether [id] can still be added: an unchosen option is closed once the cap is reached,
  /// a chosen one can always be taken off.
  bool canToggle(String id) => _multi.contains(id) || _multi.length < question.choiceCap;

  /// Adds or removes [id]; adding past the cap does nothing. Returns whether anything changed.
  bool toggle(String id) {
    if (_multi.contains(id)) {
      _multi.remove(id);
      return true;
    }
    if (_multi.length >= question.choiceCap) return false;
    _multi.add(id);
    return true;
  }

  void setScale(int n) => _scale = n;
  void setText(String value) => _text = value;

  /// Titles in the field: the comma-separated, non-empty parts.
  List<String> get titles => parseTitles(_text);

  /// More titles than the question allows.
  bool get overLimit => question.maxText != null && titles.length > question.maxText!;

  /// What is sent, or null while there is nothing (valid) to send.
  Object? get value {
    switch (question.kind) {
      case QuestionKind.single:
        return _single;
      case QuestionKind.multi:
        return _multi.isEmpty ? null : List<String>.of(_multi);
      case QuestionKind.scale:
        return _scale;
      case QuestionKind.text:
        final joined = titles.join(', ');
        if (joined.isEmpty || overLimit) return null;
        return joined.length > kMaxAnswerText ? joined.substring(0, kMaxAnswerText) : joined;
    }
  }

  bool get canSubmit => value != null;
}

/// "Solo Leveling, , Tower of God " -> ["Solo Leveling", "Tower of God"].
List<String> parseTitles(String text) => [
      for (final part in text.split(','))
        if (part.trim().isNotEmpty) part.trim(),
    ];

/// The small line under a prompt that says how to answer it.
String? questionHint(Question q) => switch (q.kind) {
      QuestionKind.single => null,
      QuestionKind.multi => q.maxChoices == null ? 'Choose any that fit' : 'Choose up to ${q.maxChoices}',
      QuestionKind.scale => null,
      QuestionKind.text => q.maxText == null ? 'Separate titles with commas' : 'Up to ${q.maxText} titles, separated by commas',
    };
