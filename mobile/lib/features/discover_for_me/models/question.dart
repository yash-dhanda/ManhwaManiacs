import 'package:manhwamaniacs/features/discover_for_me/models/lenient.dart';

enum QuestionKind {
  /// One option id.
  single,

  /// A list of option ids, up to [Question.maxChoices].
  multi,

  /// A whole number from [QuestionScale.min] to [QuestionScale.max].
  scale,

  /// Free text, comma-separated titles.
  text;

  static QuestionKind? tryParse(Object? raw) => switch (raw) {
        'single' => single,
        'multi' => multi,
        'scale' => scale,
        'text' => text,
        _ => null,
      };
}

class QuestionOption {
  const QuestionOption({required this.id, required this.label, this.hint});

  final String id, label;

  /// A short second line under the label ("Takes its time").
  final String? hint;

  /// Null without an id: an option nobody can pick has nothing to send.
  static QuestionOption? tryParse(Map<String, dynamic> json) {
    final id = leniText(json['id']);
    if (id == null) return null;
    return QuestionOption(id: id, label: leniText(json['label']) ?? id, hint: leniText(json['hint']));
  }
}

/// The 1-5 control's bounds and the words at its two ends.
class QuestionScale {
  const QuestionScale({this.min = 1, this.max = 5, this.low, this.high});

  final int min, max;
  final String? low, high;

  /// A scale that is missing, reversed or absurd still draws: the 1-5 default stands in.
  static QuestionScale parse(Object? raw) {
    if (raw is! Map<String, dynamic>) return const QuestionScale();
    final min = leniInt(raw['min']) ?? 1;
    final max = leniInt(raw['max']) ?? 5;
    if (max <= min || max - min > 10) return const QuestionScale();
    return QuestionScale(min: min, max: max, low: leniText(raw['low']), high: leniText(raw['high']));
  }

  List<int> get steps => [for (var i = min; i <= max; i++) i];
}

/// One interview question, from `GET /discover/interview` or as an adaptive follow-up in the feed.
class Question {
  const Question({
    required this.id,
    required this.prompt,
    required this.kind,
    this.group,
    this.options = const [],
    this.scale = const QuestionScale(),
    this.maxChoices,
    this.maxText,
    this.priority = 0,
  });

  final String id, prompt;
  final QuestionKind kind;

  /// The section it belongs to ("Story", "Art"), for the small label above the prompt.
  final String? group;
  final List<QuestionOption> options;
  final QuestionScale scale;

  /// Multi: how many options may be picked. Null: any.
  final int? maxChoices;

  /// Text: how many comma-separated titles. Null: the server's own limit.
  final int? maxText;
  final int priority;

  /// Null for a question the app cannot show: no id or prompt, a kind it does not know, or a
  /// single/multi with nothing to choose from. The rest of the interview carries on without it.
  static Question? tryParse(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final id = leniText(raw['id']);
    final prompt = leniText(raw['prompt']);
    final kind = QuestionKind.tryParse(raw['kind']);
    if (id == null || prompt == null || kind == null) return null;
    final options = [
      for (final o in leniMaps(raw['options']))
        if (QuestionOption.tryParse(o) case final option?) option,
    ];
    if ((kind == QuestionKind.single || kind == QuestionKind.multi) && options.isEmpty) return null;
    final cap = leniInt(raw['max_choices']);
    final text = leniInt(raw['max_text']);
    return Question(
      id: id,
      prompt: prompt,
      kind: kind,
      group: leniText(raw['group']),
      options: options,
      scale: QuestionScale.parse(raw['scale']),
      maxChoices: cap == null || cap < 1 ? null : cap,
      maxText: text == null || text < 1 ? null : text,
      priority: leniInt(raw['priority']) ?? 0,
    );
  }

  /// The most options a multi question lets through.
  int get choiceCap => maxChoices ?? options.length;

  /// A value in the shape [kind] sends, or null when [raw] is not one the question can hold.
  /// Used on what the server sends back, so a stale answer to a changed question degrades to
  /// "unanswered" and not to a control in an impossible state.
  Object? fitAnswer(Object? raw) {
    switch (kind) {
      case QuestionKind.single:
        final id = leniText(raw);
        return id != null && options.any((o) => o.id == id) ? id : null;
      case QuestionKind.multi:
        final ids = {
          for (final id in leniStrings(raw))
            if (options.any((o) => o.id == id)) id,
        }.take(choiceCap).toList();
        return ids.isEmpty ? null : ids;
      case QuestionKind.scale:
        final n = leniInt(raw);
        return n != null && n >= scale.min && n <= scale.max ? n : null;
      case QuestionKind.text:
        final text = leniText(raw);
        return text == null ? null : (text.length > kMaxAnswerText ? text.substring(0, kMaxAnswerText) : text);
    }
  }
}

/// The server's cap on a text answer.
const int kMaxAnswerText = 200;
