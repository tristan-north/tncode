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
                      _StartupTime(key: ObjectKey(turn), turn: turn),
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

/// How long Claude Code took to start for the prompt that was sent last,
/// counted up while it is starting. It is started anew for every prompt,
/// which is quick for most sessions and may not be for all, so the time is
/// there to be seen.
class _StartupTime extends StatefulWidget {
  const _StartupTime({super.key, required this.turn});

  final LiveTurn turn;

  @override
  State<_StartupTime> createState() => _StartupTimeState();
}

class _StartupTimeState extends State<_StartupTime> {
  /// From this long on, the time is drawn to be noticed.
  static const _slow = Duration(seconds: 3);

  /// Draws the time again while it is counted up.
  Timer? _tick;

  bool get _starting => widget.turn.startup == null && widget.turn.running;

  @override
  void initState() {
    super.initState();
    if (!_starting) return;
    _tick = Timer.periodic(const Duration(milliseconds: 100), (timer) {
      if (!_starting) timer.cancel();
      setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final turn = widget.turn;
    final startup = turn.startup;
    // A prompt that never reached Claude Code says why in the conversation.
    if (startup == null && !turn.running) return const SizedBox.shrink();
    final time = startup ?? turn.age;
    final seconds = (time.inMilliseconds / 1000).toStringAsFixed(1);
    return Padding(
      padding: const EdgeInsets.only(top: 5, left: 2),
      child: Text(
        startup == null
            ? 'Starting Claude Code… $seconds s'
            : 'Claude Code started in $seconds s',
        style: monoStyle.copyWith(
          fontSize: 11,
          color: time >= _slow ? colors.tertiary : colors.onSurfaceVariant,
        ),
      ),
    );
  }
}
