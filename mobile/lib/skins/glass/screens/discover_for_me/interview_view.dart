import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/question.dart';
import 'package:manhwamaniacs/features/discover_for_me/providers/interview_controller.dart';
import 'package:manhwamaniacs/skins/glass/primitives/common.dart';
import 'package:manhwamaniacs/skins/glass/primitives/glass_button.dart';
import 'package:manhwamaniacs/skins/glass/primitives/inline_notice.dart';
import 'package:manhwamaniacs/skins/glass/primitives/progress.dart';
import 'package:manhwamaniacs/skins/glass/screens/discover_for_me/question_form.dart';
import 'package:manhwamaniacs/skins/glass/type.dart';

/// The offer shown the first time: the interview or the deck, as two equal buttons. Nothing is asked
/// of the reader before they choose.
class GlassInterviewIntro extends ConsumerWidget {
  const GlassInterviewIntro({super.key, required this.total});

  /// How many questions the interview has, as the server counts them.
  final int total;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctl = ref.read(interviewControllerProvider.notifier);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Semantics(header: true, child: GlassText('Tune your picks', role: gt.typeTitle2)),
      const SizedBox(height: 8),
      GlassText(
        '${total > 0 ? 'About $total quick questions' : 'A few quick questions'}, one at a time, and every one is optional. '
        'The more you answer, the better the deck gets. Skip anything, stop whenever you like, and pick it up again from Refine.',
        role: gt.typeBody,
        color: gt.colorLabel2,
      ),
      const SizedBox(height: 24),
      GlassButton(label: 'Start the interview', variant: GlassButtonVariant.primary, size: GlassButtonSize.large, fullWidth: true, onPressed: ctl.open),
      const SizedBox(height: 12),
      GlassButton(label: 'Start with the deck instead', size: GlassButtonSize.large, fullWidth: true, onPressed: ctl.dismissIntro),
    ],);
  }
}

/// The interview: one question at a time with the progress above it, `Skip` on every question and
/// `Skip for now` to leave.
class GlassInterviewFlow extends ConsumerWidget {
  const GlassInterviewFlow({super.key, required this.view});
  final InterviewView view;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctl = ref.read(interviewControllerProvider.notifier);
    final data = view.data;
    final q = view.current;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(child: Semantics(liveRegion: true, child: GlassLabel(view.progressLabel, role: gt.typeCaption1, color: gt.colorLabel3))),
        GlassButton(label: 'Skip for now', variant: GlassButtonVariant.plain, size: GlassButtonSize.small, onPressed: ctl.close),
      ],),
      const SizedBox(height: 4),
      GlassLinearProgress(value: view.progress, label: 'Interview progress', valueLabel: view.progressLabel),
      const SizedBox(height: 20),
      if (view.saveFailed) ...[
        GlassInlineNotice(message: "Your last answer didn't save.", variant: GlassNoticeVariant.danger, actionLabel: 'Try again', onAction: ctl.retrySave),
        const SizedBox(height: 16),
      ],
      if (q != null)
        GlassQuestionForm(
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
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Semantics(header: true, liveRegion: true, child: GlassText("That's everything", role: gt.typeTitle2)),
        const SizedBox(height: 8),
        GlassText('The deck deals from your answers now. You can change any of them from Refine.', role: gt.typeBody, color: gt.colorLabel2),
        const SizedBox(height: 20),
        Wrap(spacing: 8, runSpacing: 8, children: [
          if (onBack != null) GlassButton(label: 'Back', variant: GlassButtonVariant.plain, onPressed: onBack),
          GlassButton(label: 'Back to the deck', variant: GlassButtonVariant.primary, onPressed: onDone),
        ],),
      ],);
}

/// A follow-up question dealt into the deck. It is not judged by swiping: it is answered, or skipped.
class GlassQuestionCard extends StatelessWidget {
  const GlassQuestionCard({super.key, required this.question, required this.onAnswer, required this.onSkip, required this.top});
  final Question question;
  final bool top;
  final void Function(Object value) onAnswer;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        key: const ValueKey('deck-question'),
        decoration: BoxDecoration(color: gt.colorSurface1, borderRadius: BorderRadius.circular(28), border: Border.all(color: gt.colorSeparator)),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: top
              ? SingleChildScrollView(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    GlassLabel('A quick one', role: gt.typeCaption1, color: gt.colorIris300),
                    const SizedBox(height: 8),
                    GlassQuestionForm(key: ValueKey(question.id), question: question, compact: true, submitLabel: 'Done', onSubmit: onAnswer, onSkip: onSkip),
                  ],),
                )
              : ExcludeSemantics(child: GlassLabel('A quick one', role: gt.typeCaption1, color: gt.colorIris300)),
        ),
      );
}
