import 'package:manhwamaniacs/features/discover_for_me/models/lenient.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/question.dart';

/// `GET` and `PUT /discover/interview`: the questions, what the reader answered or skipped, and
/// where the server would carry on.
class InterviewState {
  const InterviewState({
    this.questions = const [],
    this.answers = const {},
    this.skipped = const {},
    this.answered = 0,
    this.total = 0,
    this.nextId,
  });

  final List<Question> questions;

  /// Question id to the value that was sent: a String, a `List<String>` or an int.
  final Map<String, Object> answers;
  final Set<String> skipped;
  final int answered, total;
  final String? nextId;

  factory InterviewState.fromJson(Map<String, dynamic> json) {
    final questions = [
      for (final raw in (json['questions'] is List<dynamic> ? json['questions'] as List<dynamic> : const <dynamic>[]))
        if (Question.tryParse(raw) case final q?) q,
    ];
    final byId = {for (final q in questions) q.id: q};
    final rawAnswers = json['answers'];
    final answers = <String, Object>{
      if (rawAnswers is Map<String, dynamic>)
        for (final e in rawAnswers.entries)
          // An answer to a question this app does not list (an adaptive follow-up) is kept as it
          // came, so a save that sends the whole map back never erases it. One to a question it
          // does list must still fit that question, else it reads as unanswered.
          if ((byId[e.key]?.fitAnswer(e.value) ?? (byId.containsKey(e.key) ? null : _looseAnswer(e.value))) case final value?) e.key: value,
    };
    final skipped = {
      for (final id in leniStrings(json['skipped']))
        if (!answers.containsKey(id)) id,
    };
    final answered = leniInt(json['answered']);
    final total = leniInt(json['total']);
    return InterviewState(
      questions: questions,
      answers: answers,
      skipped: skipped,
      answered: answered == null || answered < 0 ? answers.length : answered,
      total: total == null || total < 0 ? questions.length : total,
      nextId: leniText(json['next_id']),
    );
  }

  Question? question(String id) {
    for (final q in questions) {
      if (q.id == id) return q;
    }
    return null;
  }

  bool isOpen(String id) => !answers.containsKey(id) && !skipped.contains(id);

  /// Nothing answered and nothing skipped: the reader has never met the interview.
  bool get isFresh => answers.isEmpty && skipped.isEmpty && answered == 0;

  /// Every question has an answer or a skip.
  bool get isDone => questions.isNotEmpty && questions.every((q) => !isOpen(q.id));

  /// Where the interview carries on: the server's pick when it is still open, else the first open one.
  Question? get resume {
    final next = nextId == null ? null : question(nextId!);
    if (next != null && isOpen(next.id)) return next;
    for (final q in questions) {
      if (isOpen(q.id)) return q;
    }
    return null;
  }

  /// The open question after [id] in list order, wrapping to the first open one; null when none is open.
  Question? openAfter(String id) {
    final i = questions.indexWhere((q) => q.id == id);
    for (var step = 1; step <= questions.length; step++) {
      final q = questions[(i + step) % questions.length];
      if (q.id != id && isOpen(q.id)) return q;
    }
    return null;
  }

  InterviewState copyWith({
    List<Question>? questions,
    Map<String, Object>? answers,
    Set<String>? skipped,
    int? answered,
    int? total,
    String? nextId,
  }) =>
      InterviewState(
        questions: questions ?? this.questions,
        answers: answers ?? this.answers,
        skipped: skipped ?? this.skipped,
        answered: answered ?? this.answered,
        total: total ?? this.total,
        nextId: nextId ?? this.nextId,
      );
}

/// A String, a whole number or a list of strings, as sent; null for anything else.
Object? _looseAnswer(Object? raw) {
  if (raw is num) return leniInt(raw);
  if (raw is List<dynamic>) {
    final ids = leniStrings(raw);
    return ids.isEmpty ? null : ids;
  }
  return leniText(raw);
}
