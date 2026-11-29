import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/core/error/app_error.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/interview_state.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/question.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/discover_for_me_providers.dart';

@immutable
class InterviewView {
  const InterviewView({
    this.data,
    this.loading = true,
    this.loadError,
    this.open = false,
    this.introHandled = false,
    this.currentId,
    this.saving = false,
    this.saveFailed = false,
  });

  /// Null until the first load answers (and for good when it fails).
  final InterviewState? data;
  final bool loading;
  final AppError? loadError;

  /// The interview is on screen, not the deck.
  final bool open;

  /// The reader has chosen between the interview and the deck on this visit, so the offer is not
  /// shown again.
  final bool introHandled;

  /// The question on screen. Null with [open]: every question has an answer or a skip.
  final String? currentId;
  final bool saving;

  /// The last save was refused or never arrived; the answers on screen are ahead of the server.
  final bool saveFailed;

  Question? get current => currentId == null ? null : data?.question(currentId!);

  /// A reader who has never met the interview is offered it before the deck, once per visit.
  bool get showIntro => data != null && data!.isFresh && !introHandled && !open;

  /// "7 of 25".
  String get progressLabel => '${data?.answered ?? 0} of ${data?.total ?? 0}';

  /// 0 to 1: how much of the list has an answer or a skip.
  double get progress {
    final d = data;
    if (d == null || d.questions.isEmpty) return 0;
    final handled = d.questions.where((q) => !d.isOpen(q.id)).length;
    return handled / d.questions.length;
  }

  InterviewView copyWith({
    InterviewState? data,
    bool? loading,
    AppError? loadError,
    bool clearLoadError = false,
    bool? open,
    bool? introHandled,
    String? currentId,
    bool clearCurrent = false,
    bool? saving,
    bool? saveFailed,
  }) =>
      InterviewView(
        data: data ?? this.data,
        loading: loading ?? this.loading,
        loadError: clearLoadError ? null : loadError ?? this.loadError,
        open: open ?? this.open,
        introHandled: introHandled ?? this.introHandled,
        currentId: clearCurrent ? null : currentId ?? this.currentId,
        saving: saving ?? this.saving,
        saveFailed: saveFailed ?? this.saveFailed,
      );
}

/// The interview flow: which question is on screen, the answers so far, and saving them.
///
/// An answer applies on screen at once and is saved in the background. Saves go one at a time, each
/// sending the interview as it now stands, so a slow save never makes the next answer wait and a
/// lost one is repaired by the next. A save that fails leaves the answers where they are and says so
/// ([InterviewView.saveFailed]); the reader's choice is never taken back to match the server.
class InterviewController extends AutoDisposeNotifier<InterviewView> {
  bool _alive = true, _dirty = false, _saving = false;

  /// Questions whose answer the reader cleared since the last good save: sent as null.
  final Set<String> _cleared = {};

  @override
  InterviewView build() {
    _alive = true;
    ref.onDispose(() => _alive = false);
    Future.microtask(load);
    return const InterviewView();
  }

  Future<void> load() async {
    if (!_alive) return;
    state = state.copyWith(loading: true, clearLoadError: true);
    final result = await ref.read(discoverForMeRepositoryProvider).interview();
    if (!_alive) return;
    state = result.fold(
      ok: (data) => state.copyWith(data: data, loading: false, currentId: state.open ? state.currentId ?? data.resume?.id : null),
      err: (e) => state.copyWith(loading: false, loadError: e),
    );
  }

  /// Opens the interview where the reader stopped, or at [questionId].
  void open({String? questionId}) {
    final d = state.data;
    final target = questionId ?? d?.resume?.id;
    state = state.copyWith(open: true, introHandled: true, currentId: target, clearCurrent: target == null);
  }

  /// Leaves the interview for the deck ("Skip for now", or done).
  void close() => state = state.copyWith(open: false, introHandled: true);

  /// "Start with the deck instead".
  void dismissIntro() => state = state.copyWith(introHandled: true);

  /// Answers [question] with [value] (null clears it), and moves to the next open question.
  /// A question the interview does not list, an adaptive follow-up answered from the deck, is
  /// recorded the same way.
  Future<void> answer(Question question, Object? value) async {
    final d = await _loaded();
    if (d == null) return;
    final answers = {...d.answers};
    if (value == null) {
      answers.remove(question.id);
      _cleared.add(question.id);
    } else {
      answers[question.id] = value;
      _cleared.remove(question.id);
    }
    final skipped = {...d.skipped}..remove(question.id);
    _apply(d.copyWith(answers: answers, skipped: skipped, answered: answers.length), question);
  }

  Future<void> skip(Question question) async {
    final d = await _loaded();
    if (d == null) return;
    final had = d.answers.containsKey(question.id);
    final answers = {...d.answers}..remove(question.id);
    if (had) _cleared.add(question.id);
    _apply(d.copyWith(answers: answers, skipped: {...d.skipped, question.id}, answered: answers.length), question);
  }

  /// Back one question in list order, to look at or change an earlier answer.
  void back() {
    final d = state.data;
    if (d == null || d.questions.isEmpty) return;
    final i = state.currentId == null ? d.questions.length : d.questions.indexWhere((q) => q.id == state.currentId);
    if (i > 0) state = state.copyWith(currentId: d.questions[i - 1].id);
  }

  bool get canGoBack {
    final d = state.data;
    if (d == null || d.questions.isEmpty) return false;
    return state.currentId == null || d.questions.indexWhere((q) => q.id == state.currentId) > 0;
  }

  Future<void> retrySave() => _save();

  Future<InterviewState?> _loaded() async {
    if (state.data == null) await load();
    return state.data;
  }

  void _apply(InterviewState next, Question answered) {
    // Only moves on when the answered question is the one on screen; an answer from a deck card
    // leaves the interview's own place alone.
    final onScreen = state.open && state.currentId == answered.id;
    final nextOpen = next.openAfter(answered.id)?.id;
    state = state.copyWith(data: next, currentId: onScreen ? nextOpen : state.currentId, clearCurrent: onScreen && nextOpen == null);
    unawaited(_save());
  }

  Future<void> _save() async {
    _dirty = true;
    if (_saving) return;
    _saving = true;
    state = state.copyWith(saving: true);
    try {
      while (_dirty && _alive) {
        _dirty = false;
        final d = state.data;
        if (d == null) return;
        final sent = {..._cleared};
        final result = await ref.read(discoverForMeRepositoryProvider).saveInterview(
          answers: {for (final id in sent) id: null, ...d.answers},
          skipped: d.skipped,
        );
        if (!_alive) return;
        if (result.isOk) {
          _cleared.removeAll(sent);
          final now = state.data;
          // The server's counts, over the reader's own answers: those can be a tap ahead of it.
          state = state.copyWith(
            data: now?.copyWith(answered: result.value.answered, total: result.value.total, nextId: result.value.nextId),
            saveFailed: false,
          );
        } else if (_refused(result.error)) {
          // A value the server will never take: retrying would loop, so the screen goes back to
          // what the server holds.
          _cleared.clear();
          state = state.copyWith(saveFailed: true);
          await load();
          return;
        } else {
          _dirty = true;
          state = state.copyWith(saveFailed: true);
          return;
        }
      }
    } finally {
      _saving = false;
      if (_alive) state = state.copyWith(saving: false);
    }
  }

  bool _refused(AppError e) => e is ApiError && e.statusCode == 422;
}

final interviewControllerProvider = NotifierProvider.autoDispose<InterviewController, InterviewView>(
  InterviewController.new,
  name: 'interviewController',
);
