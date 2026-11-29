import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'dart:async';

import 'agent.dart';
import 'live_turn.dart';
import 'question_panel.dart';
import 'theme.dart';

/// The box at the bottom of the page that a prompt to Claude is typed in.
/// Enter sends it and Shift+Enter starts a new line.
///
/// While the box is empty it shows, as a hint, what Claude expects to be
/// said next, if it has said. Tab or the right arrow puts that in the box
/// to be changed or sent. When Claude has asked something, its questions
/// take the place of the box until they are answered.
class Composer extends StatefulWidget {
  const Composer({
    super.key,
    required this.agent,
    required this.session,
    required this.canSend,
    required this.onSend,
  });

  final Agent agent;

  /// The path of the session that is shown, which is the one typed to.
  final String? session;

  /// Whether a prompt can be sent now.
  final bool canSend;
  final ValueChanged<String> onSend;

  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> {
  final _field = TextEditingController();
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    // The keys and the button depend on whether the box is empty.
    _field.addListener(() => setState(() {}));
    // The box takes the keyboard when it appears. Its autofocus would not
    // do: the page asks first, for its shortcuts.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _field.dispose();
    _focus.dispose();
    super.dispose();
  }

  String? get _suggestion => widget.agent.suggestionFor(widget.session);

  /// Whether Claude's questions were in the place of the box when this was
  /// last built.
  bool _asked = false;

  void _send() {
    final text = _field.text.trim();
    // Enter in an empty box does not send the suggestion.
    if (text.isEmpty || !widget.canSend) return;
    widget.onSend(text);
    _field.clear();
  }

  void _takeSuggestion() {
    final suggestion = _suggestion;
    if (suggestion == null) return;
    _field.value = TextEditingValue(
      text: suggestion,
      selection: TextSelection.collapsed(offset: suggestion.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final agent = widget.agent;
    final questions = agent.questions;
    final problem = agent.problem;
    final notice = agent.notice;
    final suggestion = _suggestion;
    final empty = _field.text.isEmpty;
    final turn = agent.turn?.session.path == widget.session ? agent.turn : null;
    // The box that comes back when the questions are answered is a new one,
    // which takes the keyboard as the first did.
    if (_asked && questions == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    }
    _asked = questions != null;
    return Material(
      color: colors.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (agent.busy)
            LinearProgressIndicator(
              minHeight: 2,
              color: colors.tertiary,
              backgroundColor: colors.outlineVariant,
            )
          else
            Divider(height: 2, thickness: 1, color: colors.outlineVariant),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 960),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (problem != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          problem,
                          style: TextStyle(fontSize: 12, color: colors.error),
                        ),
                      ),
                    if (notice != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          notice,
                          style: TextStyle(
                            fontSize: 12,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    if (questions != null)
                      QuestionPanel(
                        // Its state is of these questions and no others.
                        key: ObjectKey(questions),
                        questions: questions,
                        onAnswer: agent.answer,
                        onDismiss: agent.dismissQuestions,
                      )
                    else
                      _buildField(suggestion, empty),
                    if (turn != null)
                      // Its state is of this turn and no other.
                      _TurnTimes(key: ObjectKey(turn), turn: turn),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildField(String? suggestion, bool empty) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          // These are found before the keys reach the box, or the page,
          // which would move the keyboard to the next control for Tab.
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.enter): _send,
              const SingleActivator(LogicalKeyboardKey.numpadEnter): _send,
              if (empty && suggestion != null) ...{
                const SingleActivator(LogicalKeyboardKey.tab): _takeSuggestion,
                const SingleActivator(LogicalKeyboardKey.arrowRight):
                    _takeSuggestion,
              },
            },
            child: TextField(
              controller: _field,
              focusNode: _focus,
              minLines: 1,
              maxLines: 8,
              style: const TextStyle(fontSize: 14, height: 1.4),
              decoration: InputDecoration(
                hintText: suggestion ?? 'Message Claude',
                hintMaxLines: 1,
                isDense: true,
                border: const OutlineInputBorder(),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        IconButton.filledTonal(
          tooltip: widget.agent.busy ? 'Claude is at work' : 'Send (Enter)',
          icon: const Icon(Icons.arrow_upward, size: 18),
          onPressed: empty || !widget.canSend ? null : _send,
        ),
      ],
    );
  }
}

/// What is being waited for, for the prompt that was sent last, and for how
/// long: Claude Code to start, which it does anew for every prompt, and then
/// Claude to begin each of its answers. Either is quick most of the time, so
/// the times are there to be seen when it is not. How long the start took
/// stays when it is over.
class _TurnTimes extends StatefulWidget {
  const _TurnTimes({super.key, required this.turn});

  final LiveTurn turn;

  @override
  State<_TurnTimes> createState() => _TurnTimesState();
}

class _TurnTimesState extends State<_TurnTimes> {
  /// From this long on, a time is drawn to be noticed.
  static const _slowStart = Duration(seconds: 3);
  static const _slowAnswer = Duration(seconds: 10);

  /// Draws the times again while they are counted up.
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    if (!widget.turn.running) return;
    _tick = Timer.periodic(const Duration(milliseconds: 100), (timer) {
      if (!widget.turn.running) timer.cancel();
      setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  static String _seconds(Duration time) =>
      '${(time.inMilliseconds / 1000).toStringAsFixed(1)} s';

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final turn = widget.turn;
    final startup = turn.startup;
    final waiting = turn.waiting;
    // A prompt that never reached Claude Code says why in the conversation.
    if (startup == null && !turn.running) return const SizedBox.shrink();
    final start = startup ?? turn.age;
    TextStyle noticed(bool slow) =>
        TextStyle(color: slow ? colors.tertiary : colors.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.only(top: 5, left: 2),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: startup == null
                  ? 'Starting Claude Code… ${_seconds(start)}'
                  : 'Claude Code started in ${_seconds(start)}',
              style: noticed(start >= _slowStart),
            ),
            if (waiting != null)
              TextSpan(
                text: '  ·  Waiting for Claude… ${_seconds(waiting)}',
                style: noticed(waiting >= _slowAnswer),
              ),
          ],
        ),
        style: monoStyle.copyWith(fontSize: 11),
      ),
    );
  }
}
