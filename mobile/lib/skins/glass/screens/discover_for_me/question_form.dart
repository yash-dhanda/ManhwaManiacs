import 'package:flutter/services.dart' show TextCapitalization, TextInputAction;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:manhwamaniacs/features/discover_for_me/deck/question_input.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/question.dart';
import 'package:manhwamaniacs/skins/contract.g.dart';
import 'package:manhwamaniacs/skins/glass/primitives/chip.dart';
import 'package:manhwamaniacs/skins/glass/primitives/common.dart';
import 'package:manhwamaniacs/skins/glass/primitives/glass_button.dart';
import 'package:manhwamaniacs/skins/glass/primitives/text_field.dart';
import 'package:manhwamaniacs/skins/glass/type.dart';

/// One question of the interview: the group as a small label, the prompt, a line on how to answer,
/// and the control for its kind. A single choice answers on the tap; every other kind answers with
/// [submitLabel]. `Skip` is on every question.
///
/// Used full width by the interview and, [compact], inside the deck's follow-up card.
class GlassQuestionForm extends ConsumerStatefulWidget {
  const GlassQuestionForm({
    super.key,
    required this.question,
    required this.onSubmit,
    required this.onSkip,
    this.initial,
    this.onBack,
    this.submitLabel = 'Next',
    this.compact = false,
  });

  final Question question;

  /// The answer already given, shown selected so it can be changed.
  final Object? initial;
  final ValueChanged<Object> onSubmit;
  final VoidCallback onSkip;
  final VoidCallback? onBack;
  final String submitLabel;
  final bool compact;

  @override
  ConsumerState<GlassQuestionForm> createState() => _GlassQuestionFormState();
}

class _GlassQuestionFormState extends ConsumerState<GlassQuestionForm> {
  late QuestionDraft _draft = QuestionDraft(widget.question, widget.initial);
  late final TextEditingController _text = TextEditingController(text: _draft.text);

  @override
  void didUpdateWidget(GlassQuestionForm old) {
    super.didUpdateWidget(old);
    if (old.question.id != widget.question.id) {
      _draft = QuestionDraft(widget.question, widget.initial);
      _text.text = _draft.text;
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final v = _draft.value;
    if (v != null) widget.onSubmit(v);
  }

  void _pick(String id) {
    glassFire(ref, HapticEvent.select);
    switch (widget.question.kind) {
      case QuestionKind.single:
        setState(() => _draft.pick(id));
        widget.onSubmit(id);
      case QuestionKind.multi:
        setState(() => _draft.toggle(id));
      case QuestionKind.scale:
      case QuestionKind.text:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = widget.question;
    final hint = questionHint(q);
    final single = q.kind == QuestionKind.single;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      if (q.group != null) Padding(padding: const EdgeInsets.only(bottom: 4), child: GlassLabel(q.group!, role: gt.typeCaption1, color: gt.colorLabel3)),
      Semantics(header: true, child: GlassText(q.prompt, role: widget.compact ? gt.typeTitle3 : gt.typeTitle2)),
      if (hint != null) Padding(padding: const EdgeInsets.only(top: 4), child: GlassText(hint, role: gt.typeFootnote, color: gt.colorLabel2)),
      const SizedBox(height: 16),
      switch (q.kind) {
        QuestionKind.single || QuestionKind.multi => Wrap(spacing: 8, runSpacing: 10, children: [
            for (final o in q.options)
              Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                GlassChip(
                  label: o.label,
                  selected: _draft.isChosen(o.id),
                  // A chip past the cap is closed until one is taken off.
                  enabled: single || _draft.canToggle(o.id),
                  semanticsLabel: o.hint == null ? null : '${o.label}, ${o.hint}',
                  onPressed: () => _pick(o.id),
                ),
                if (o.hint != null) Padding(padding: const EdgeInsets.only(left: 12, top: 2), child: GlassLabel(o.hint!, role: gt.typeCaption2, color: gt.colorLabel3)),
              ],),
          ],),
        QuestionKind.scale => _Scale(
            question: q,
            value: _draft.scale,
            onPick: (n) {
              glassFire(ref, HapticEvent.select);
              setState(() => _draft.setScale(n));
            },
          ),
        QuestionKind.text => GlassTextField(
            label: 'Titles',
            hint: 'Solo Leveling, Tower of God',
            controller: _text,
            helper: _draft.overLimit ? null : '${_draft.titles.length}${q.maxText == null ? '' : ' of ${q.maxText}'} titles',
            error: _draft.overLimit ? 'That is more than ${q.maxText} titles.' : null,
            textInputAction: TextInputAction.done,
            textCapitalization: TextCapitalization.words,
            onChanged: (v) => setState(() => _draft.setText(v)),
            onSubmitted: (_) => _submit(),
          ),
      },
      const SizedBox(height: 20),
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        if (widget.onBack != null) GlassButton(label: 'Back', variant: GlassButtonVariant.plain, onPressed: widget.onBack),
        GlassButton(label: 'Skip', onPressed: widget.onSkip),
        if (!single) GlassButton(label: widget.submitLabel, variant: GlassButtonVariant.primary, onPressed: _draft.canSubmit ? _submit : null),
      ],),
    ],);
  }
}

/// The 1-5 control: a chip for each step, the words for its two ends under them.
class _Scale extends StatelessWidget {
  const _Scale({required this.question, required this.value, required this.onPick});
  final Question question;
  final int? value;
  final ValueChanged<int> onPick;

  @override
  Widget build(BuildContext context) {
    final s = question.scale;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final n in s.steps)
          GlassChip(
            label: '$n',
            selected: value == n,
            semanticsLabel: '$n${n == s.min && s.low != null ? ', ${s.low}' : (n == s.max && s.high != null ? ', ${s.high}' : '')}',
            onPressed: () => onPick(n),
          ),
      ],),
      if (s.low != null || s.high != null)
        Padding(
          padding: const EdgeInsets.only(top: 6, left: 4, right: 4),
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            GlassLabel(s.low ?? '', role: gt.typeCaption1, color: gt.colorLabel3),
            GlassLabel(s.high ?? '', role: gt.typeCaption1, color: gt.colorLabel3),
          ],),
        ),
    ],);
  }
}
