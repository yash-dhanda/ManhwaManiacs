import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/question.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/interview_controller.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_banner_strip.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_button.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_progress.dart';
import 'package:manhwamaniacs/skins/cinematic/screens/discover_for_me/question_form.dart';
import 'package:manhwamaniacs/skins/cinematic/tokens.g.dart';
import 'package:manhwamaniacs/skins/cinematic/type.dart';

/// The offer shown the first time: the interview or the deck, with equal weight. Nothing is
/// asked of the reader before they choose.
class CineInterviewIntro extends ConsumerWidget {
  const CineInterviewIntro({super.key, required this.total});

  /// How many questions the interview has, as the server counts them.
  final int total;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.cine;
    final ctl = ref.read(interviewControllerProvider.notifier);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      CineRoleText('THE INTERVIEW', c.typeKicker, color: c.colorSpot),
      SizedBox(height: c.space2),
      Semantics(header: true, child: CineRoleText('Tell the desk what you like.', c.typeHeadline)),
      SizedBox(height: c.space3),
      CineRoleText(
        '${total > 0 ? 'About $total questions' : 'A few questions'}, one at a time, and none of them required. The more you answer, the sharper the deck. '
        'Skip anything, stop whenever you like, and pick it up again from Refine.',
        c.typeDeck,
        color: c.colorInk60,
      ),
      SizedBox(height: c.space6),
      CineButton(label: 'Start the interview', fullWidth: true, onPressed: ctl.open),
      SizedBox(height: c.space3),
      CineButton(label: 'Start with the deck instead', variant: CineButtonVariant.secondary, fullWidth: true, onPressed: ctl.dismissIntro),
    ],);
  }
}

/// The interview: one question at a time with the progress above it, `Skip` on every question and
/// `Skip for now` to leave.
class CineInterviewFlow extends ConsumerWidget {
  const CineInterviewFlow({super.key, required this.view});
  final InterviewView view;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.cine;
    final ctl = ref.read(interviewControllerProvider.notifier);
    final data = view.data;
    final q = view.current;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(child: Semantics(liveRegion: true, child: CineRoleText('THE INTERVIEW · ${view.progressLabel.toUpperCase()}', c.typeKicker, color: c.colorInk60))),
        CineButton(label: 'Skip for now', variant: CineButtonVariant.quiet, size: CineButtonSize.sm, onPressed: ctl.close),
      ],),
      SizedBox(height: c.space2),
      CineRuleProgress(value: view.progress, semanticLabel: 'Interview progress'),
      SizedBox(height: c.space5),
      if (view.saveFailed) ...[
        CineBannerStrip(
          tone: CineBannerTone.correction,
          line: "Your last answer didn't save.",
          actions: [CineBannerAction('Try again', ctl.retrySave)],
        ),
        SizedBox(height: c.space4),
      ],
      if (q != null)
        CineQuestionForm(
          key: ValueKey(q.id),
          question: q,
          initial: data?.answers[q.id],
          onBack: ctl.canGoBack ? ctl.back : null,
          onSubmit: (v) => ctl.answer(q, v),
          onSkip: () => ctl.skip(q),
        )
      else
        _Done(onBack: ctl.canGoBack ? ctl.back : null, onDone: ctl.close),
    ],);
  }
}

class _Done extends StatelessWidget {
  const _Done({required this.onDone, this.onBack});
  final VoidCallback onDone;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final c = context.cine;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      CineRoleText('ALL DONE', c.typeKicker, color: c.colorSet),
      SizedBox(height: c.space2),
      Semantics(header: true, liveRegion: true, child: CineRoleText("That's the lot.", c.typeHeadline)),
      SizedBox(height: c.space3),
      CineRoleText('The deck deals from your answers now. You can change any of them from Refine.', c.typeDeck, color: c.colorInk60),
      SizedBox(height: c.space6),
      Wrap(spacing: c.space2, runSpacing: c.space2, children: [
        if (onBack != null) CineButton(label: 'Back', variant: CineButtonVariant.quiet, onPressed: onBack),
        CineButton(label: 'Back to the deck', onPressed: onDone),
      ],),
    ],);
  }
}

/// A follow-up question dealt into the deck. It is not judged by swiping: it is answered, or skipped.
class CineQuestionCard extends StatelessWidget {
  const CineQuestionCard({super.key, required this.question, required this.onAnswer, required this.onSkip, required this.top});
  final Question question;
  final bool top;
  final void Function(Object value) onAnswer;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) {
    final c = context.cine;
    return Container(
      key: const Key('deck-question'),
      decoration: BoxDecoration(color: c.colorPaper2, border: Border.all(color: c.colorInk30)),
      padding: EdgeInsets.all(c.space4),
      child: top
          ? SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                CineRoleText('A QUICK ONE', c.typeKicker, color: c.colorSpot),
                SizedBox(height: c.space3),
                CineQuestionForm(key: ValueKey(question.id), question: question, compact: true, submitLabel: 'Done', onSubmit: onAnswer, onSkip: onSkip),
              ],),
            )
          : ExcludeSemantics(child: CineRoleText('A QUICK ONE', c.typeKicker, color: c.colorSpot)),
    );
  }
}
