import 'package:flutter/material.dart';
import 'package:manhwamaniacs/features/discover_for_me/deck/question_input.dart';
import 'package:manhwamaniacs/features/discover_for_me/models/question.dart';
import 'package:manhwamaniacs/skins/cinematic/feedback.dart';
import 'package:manhwamaniacs/skins/cinematic/focus_ring.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_button.dart';
import 'package:manhwamaniacs/skins/cinematic/primitives/cine_text_field.dart';
import 'package:manhwamaniacs/skins/cinematic/tokens.g.dart';
import 'package:manhwamaniacs/skins/cinematic/type.dart';
import 'package:manhwamaniacs/skins/contract.g.dart';

/// One question of the interview, set in the magazine's voice: the group as a kicker, the prompt as
/// a headline, a line on how to answer, and the control for its kind. A single choice answers on
/// the tap; every other kind answers with [submitLabel]. `Skip` is on every question.
///
/// Used full width by the interview and, [compact], inside the deck's follow-up card.
class CineQuestionForm extends StatefulWidget {
  const CineQuestionForm({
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
  State<CineQuestionForm> createState() => _CineQuestionFormState();
}

class _CineQuestionFormState extends State<CineQuestionForm> {
  late QuestionDraft _draft = QuestionDraft(widget.question, widget.initial);
  late final TextEditingController _text = TextEditingController(text: _draft.text);

  @override
  void didUpdateWidget(CineQuestionForm old) {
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
    cineFeedback(context, HapticEvent.select);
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
    final c = context.cine;
    final q = widget.question;
    final hint = questionHint(q);
    final single = q.kind == QuestionKind.single;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      if (q.group != null) ...[CineRoleText(q.group!, c.typeKicker, color: c.colorInk60), SizedBox(height: c.space2)],
      Semantics(header: true, child: CineRoleText(q.prompt, widget.compact ? c.typeSubhead : c.typeHeadline)),
      if (hint != null) ...[SizedBox(height: c.space2), CineRoleText(hint, c.typeCaption, color: c.colorInk60)],
      SizedBox(height: c.space4),
      switch (q.kind) {
        QuestionKind.single || QuestionKind.multi => Wrap(spacing: c.space2, runSpacing: c.space2, children: [
            for (final o in q.options)
              _Choice(
                label: o.label,
                hint: o.hint,
                selected: _draft.isChosen(o.id),
                // A chip past the cap is closed, and says so, until one is taken off.
                enabled: single || _draft.canToggle(o.id),
                onTap: () => _pick(o.id),
              ),
          ],),
        QuestionKind.scale => _Scale(
            question: q,
            value: _draft.scale,
            onPick: (n) {
              cineFeedback(context, HapticEvent.select);
              setState(() => _draft.setScale(n));
            },
          ),
        QuestionKind.text => CineTextField(
            label: 'Titles',
            controller: _text,
            hint: 'Solo Leveling, Tower of God',
            helperText: _draft.overLimit ? null : '${_draft.titles.length}${q.maxText == null ? '' : ' of ${q.maxText}'} titles',
            errorText: _draft.overLimit ? 'That is more than ${q.maxText} titles.' : null,
            textInputAction: TextInputAction.done,
            textCapitalization: TextCapitalization.words,
            onChanged: (v) => setState(() => _draft.setText(v)),
            onSubmitted: (_) => _submit(),
          ),
      },
      SizedBox(height: c.space5),
      Wrap(spacing: c.space2, runSpacing: c.space2, crossAxisAlignment: WrapCrossAlignment.center, children: [
        if (widget.onBack != null) CineButton(label: 'Back', variant: CineButtonVariant.quiet, onPressed: widget.onBack),
        CineButton(label: 'Skip', variant: CineButtonVariant.secondary, onPressed: widget.onSkip),
        if (!single) CineButton(label: widget.submitLabel, onPressed: _draft.canSubmit ? _submit : null),
      ],),
    ],);
  }
}

/// A choice chip: square and ruled, filled when chosen, with the hint under the label.
class _Choice extends StatelessWidget {
  const _Choice({required this.label, required this.selected, required this.enabled, required this.onTap, this.hint});
  final String label;
  final String? hint;
  final bool selected, enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.cine;
    // `paper.0` is the black a filled chip sets its label in.
    final black = c.colorPaper0;
    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      label: hint == null ? label : '$label, $hint',
      excludeSemantics: true,
      onTap: enabled ? onTap : null,
      child: CinePressable(
        enabled: enabled,
        onTap: onTap,
        builder: (context, st) => Container(
          constraints: const BoxConstraints(minHeight: 44, minWidth: 64),
          padding: EdgeInsets.symmetric(horizontal: c.space4, vertical: c.space2),
          decoration: BoxDecoration(
            color: selected ? c.colorInk100 : (st.pressed ? c.colorPaper3 : Colors.transparent),
            border: Border.all(color: selected ? c.colorInk100 : (enabled ? c.colorInk60 : c.colorInk30)),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            CineRoleText(label, c.typeLabel, color: selected ? black : (enabled ? c.colorInk100 : c.colorInk30)),
            if (hint != null) CineRoleText(hint!, c.typeCaption, color: selected ? black : (enabled ? c.colorInk60 : c.colorInk30)),
          ],),
        ),
      ),
    );
  }
}

/// The 1-5 control: numbered squares, the words for the two ends under them.
class _Scale extends StatelessWidget {
  const _Scale({required this.question, required this.value, required this.onPick});
  final Question question;
  final int? value;
  final ValueChanged<int> onPick;

  @override
  Widget build(BuildContext context) {
    final c = context.cine;
    final s = question.scale;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: c.space2, runSpacing: c.space2, children: [
        for (final n in s.steps)
          Semantics(
            button: true,
            selected: value == n,
            label: '$n${n == s.min && s.low != null ? ', ${s.low}' : (n == s.max && s.high != null ? ', ${s.high}' : '')}',
            excludeSemantics: true,
            onTap: () => onPick(n),
            child: CinePressable(
              onTap: () => onPick(n),
              builder: (context, st) => Container(
                width: 48,
                height: 48,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: value == n ? c.colorInk100 : (st.pressed ? c.colorPaper3 : Colors.transparent),
                  border: Border.all(color: value == n ? c.colorInk100 : c.colorInk60),
                ),
                child: CineRoleText('$n', c.typeNumeral, color: value == n ? c.colorPaper0 : c.colorInk100),
              ),
            ),
          ),
      ],),
      if (s.low != null || s.high != null) ...[
        SizedBox(height: c.space2),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          CineRoleText(s.low ?? '', c.typeCaption, color: c.colorInk60),
          CineRoleText(s.high ?? '', c.typeCaption, color: c.colorInk60),
        ],),
      ],
    ],);
  }
}
