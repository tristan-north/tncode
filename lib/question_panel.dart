import 'package:material_ui/material_ui.dart';

import 'questions.dart';

/// The questions that Claude has asked, each with its options to pick from
/// and a box to answer in other words. They are sent when all have answers.
class QuestionPanel extends StatefulWidget {
  const QuestionPanel({
    super.key,
    required this.questions,
    required this.onAnswer,
    required this.onDismiss,
  });

  final Questions questions;

  /// Called with the answer to each question, by the question's text.
  final ValueChanged<Map<String, String>> onAnswer;
  final VoidCallback onDismiss;

  @override
  State<QuestionPanel> createState() => _QuestionPanelState();
}

class _QuestionPanelState extends State<QuestionPanel> {
  /// The labels of the options picked, for each question.
  late final _picked = [for (final _ in widget.questions.questions) <String>{}];

  /// The boxes for an answer in other words, for each question.
  late final _others = [
    for (final _ in widget.questions.questions)
      TextEditingController()..addListener(() => setState(() {})),
  ];

  @override
  void dispose() {
    for (final other in _others) {
      other.dispose();
    }
    super.dispose();
  }

  void _pick(int i, String label) {
    final picked = _picked[i];
    setState(() {
      if (widget.questions.questions[i].multiSelect) {
        if (!picked.remove(label)) picked.add(label);
      } else {
        // One answer: an option, or other words.
        picked
          ..clear()
          ..add(label);
        _others[i].clear();
      }
    });
  }

  void _otherChanged(int i, String text) {
    final question = widget.questions.questions[i];
    if (!question.multiSelect && text.trim().isNotEmpty) {
      setState(_picked[i].clear);
    }
  }

  /// The answer to question [i]: the labels picked, in the order of the
  /// options, and then the other words. Empty when there is none yet.
  String _answer(int i) {
    final picked = _picked[i];
    final other = _others[i].text.trim();
    return [
      for (final option in widget.questions.questions[i].options)
        if (picked.contains(option.label)) option.label,
      if (other.isNotEmpty) other,
    ].join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final questions = widget.questions.questions;
    final answers = {
      for (final (i, question) in questions.indexed) question.text: _answer(i),
    };
    final complete = answers.values.every((answer) => answer.isNotEmpty);
    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        border: Border.all(color: colors.tertiary.withValues(alpha: 0.6)),
        borderRadius: BorderRadius.circular(8),
      ),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Four questions of four options are taller than a small window.
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.5,
            ),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, question) in questions.indexed) ...[
                    if (i > 0) const SizedBox(height: 14),
                    _buildQuestion(i, question),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: widget.onDismiss,
                child: const Text('Dismiss'),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: complete ? () => widget.onAnswer(answers) : null,
                child: const Text('Answer'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildQuestion(int i, Question question) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (question.header.isNotEmpty) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                decoration: ShapeDecoration(
                  color: colors.tertiary,
                  shape: const StadiumBorder(),
                ),
                child: Text(
                  question.header,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: colors.surface,
                  ),
                ),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Text(
                question.text,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        for (final option in question.options)
          _Option(
            label: option.label,
            description: option.description,
            picked: _picked[i].contains(option.label),
            multiSelect: question.multiSelect,
            onTap: () => _pick(i, option.label),
          ),
        Padding(
          padding: const EdgeInsets.only(left: 6, top: 4),
          child: TextField(
            controller: _others[i],
            onChanged: (text) => _otherChanged(i, text),
            style: const TextStyle(fontSize: 13),
            decoration: InputDecoration(
              hintText: question.multiSelect
                  ? 'Something else as well…'
                  : 'Something else…',
              isDense: true,
              border: const OutlineInputBorder(),
            ),
          ),
        ),
      ],
    );
  }
}

/// An option of a question: a radio button, or a checkbox when several can
/// be picked, with the option's label and what it means.
class _Option extends StatelessWidget {
  const _Option({
    required this.label,
    required this.description,
    required this.picked,
    required this.multiSelect,
    required this.onTap,
  });

  final String label;
  final String description;
  final bool picked;
  final bool multiSelect;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final icon = switch ((multiSelect, picked)) {
      (true, true) => Icons.check_box,
      (true, false) => Icons.check_box_outline_blank,
      (false, true) => Icons.radio_button_checked,
      (false, false) => Icons.radio_button_unchecked,
    };
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              icon,
              size: 18,
              color: picked ? colors.tertiary : colors.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: label,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    if (description.isNotEmpty)
                      TextSpan(
                        text: '  $description',
                        style: TextStyle(color: colors.onSurfaceVariant),
                      ),
                  ],
                ),
                style: const TextStyle(fontSize: 13),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
