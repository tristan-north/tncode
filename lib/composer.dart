import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'dart:async';

import 'agent.dart';
import 'command_menu.dart';
import 'commands.dart';
import 'conversation.dart';
import 'live_turn.dart';
import 'question_panel.dart';
import 'rewind.dart';
import 'rewind_panel.dart';
import 'sessions.dart';
import 'text_editing.dart';
import 'theme.dart';

/// The box at the bottom of the page that a prompt to Claude is typed in.
/// Enter sends it and Shift+Enter starts a new line.
///
/// While the box is empty it shows, as a hint, what Claude expects to be
/// said next, if it has said. Tab or the right arrow puts that in the box
/// to be changed or sent. When Claude has asked something, its questions
/// take the place of the box until they are answered.
///
/// While a slash and the start of a command's name are all that is in the
/// box, a menu over it offers the commands of the project that it can be
/// completed to. The arrows pick one, Tab or Enter puts it in the box, and
/// Escape closes the menu.
///
/// Pasting when the clipboard holds an image and no text attaches the image
/// to the prompt. The images that are attached are shown over the box, each
/// with a button that takes it off, as Backspace in an empty box does for
/// the last. They are sent with what is typed, or by themselves.
///
/// What is typed and attached is of the session that is shown. It is put
/// aside when another is shown, and comes back with its session.
///
/// `/rewind` is not sent to Claude: it is done here, in a panel that takes
/// the place of the box, as Claude's questions do. Escape pressed twice
/// empties the box, and in an empty box opens that panel.
class Composer extends StatefulWidget {
  const Composer({
    super.key,
    required this.agent,
    required this.session,
    required this.projectDir,
    required this.canSend,
    required this.onSend,
    required this.rewinder,
    this.notice,
    this.onTyped,
  });

  final Agent agent;

  /// The path of the session that is shown, which is the one typed to.
  final String? session;

  /// The directory of that session's project, whose slash commands are
  /// offered.
  final String? projectDir;

  /// Whether a prompt can be sent now.
  final bool canSend;

  /// Called with what was typed and the images that were attached, as PNG
  /// files.
  final void Function(String text, List<Uint8List> images) onSend;

  /// What `/rewind` is done with.
  final Rewinder rewinder;

  /// What to know of the session that is shown, which is said over the box.
  final String? notice;

  /// Called with the path of the session that is shown whenever what is
  /// in the box changes, and with whether anything is typed or attached.
  final void Function(String? session, bool typed)? onTyped;

  /// The command that rewinds, which Claude Code does not have for the SDK.
  static const rewindCommand = SlashCommand(
    name: 'rewind',
    description: 'Rewind the conversation to before an earlier prompt',
  );

  /// The channel of the app's runner that gives the image on the clipboard.
  static const clipboard = MethodChannel('tncode/clipboard');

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
    _field.addListener(_typed);
    // The commands come from the agent a moment after they are asked for.
    widget.agent.addListener(_agentChanged);
    _menu.show();
    HardwareKeyboard.instance.addHandler(_typedElsewhere);
    // The box takes the keyboard when it appears. Its autofocus would not
    // do: the page asks first, for its shortcuts.
    _focusSoon();
  }

  /// Gives the box the keyboard once it is there, after this frame.
  void _focusSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void didUpdateWidget(Composer old) {
    super.didUpdateWidget(old);
    if (old.agent != widget.agent) {
      old.agent.removeListener(_agentChanged);
      widget.agent.addListener(_agentChanged);
    }
    if (old.session != widget.session) {
      // A rewind is of the session that it was asked for in.
      _rewinding = false;
      // So is what is in the box, which waits there for the session to be
      // shown again.
      _drafts[old.session] = (_field.value, _images);
      final draft = _drafts.remove(widget.session);
      _attached = draft?.$2 ?? const [];
      _field.value = draft?.$1 ?? TextEditingValue.empty;
      _reportTyped();
    }
    // The start of a command that is in the box is now of another project.
    if (old.projectDir != widget.projectDir && _query != null) _loadCommands();
  }

  /// What was in the box, and the images attached, when each of the other
  /// sessions was last shown, by the session's path.
  final _drafts = <String?, (TextEditingValue, List<EntryImage>)>{};

  @override
  void dispose() {
    widget.agent.removeListener(_agentChanged);
    HardwareKeyboard.instance.removeHandler(_typedElsewhere);
    _field.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// What is typed when nothing takes text goes to the box, which takes the
  /// keyboard with it. So a click on the page, which takes the keyboard from
  /// the box, does not have to be followed by one in the box. What is typed
  /// in another box stays there, and so does what is typed while a menu or
  /// the like is over the page, or with Control or Alt held. The right
  /// arrow takes the suggestion, as it does in the box.
  bool _typedElsewhere(KeyEvent event) {
    if (event is KeyUpEvent || !mounted) return false;
    final character = event.character;
    final types =
        character != null &&
        character.isNotEmpty &&
        !character.runes.any((rune) => rune < 0x20 || rune == 0x7f);
    final suggestion = _suggestion;
    final takes =
        event.logicalKey == LogicalKeyboardKey.arrowRight &&
        !HardwareKeyboard.instance.isShiftPressed &&
        suggestion != null &&
        _field.text.isEmpty;
    if (!types && !takes) return false;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return false;
    }
    // The box is not there while questions or a rewind are in its place.
    if (_focus.context == null || _focus.hasFocus) return false;
    if (ModalRoute.of(context)?.isCurrent == false) return false;
    if (typingInTextField) return false;
    if (takes) {
      _field.setTextAtEnd(suggestion);
    } else {
      _field.insert(character!);
    }
    _focus.requestFocus();
    return true;
  }

  String? get _suggestion => widget.agent.suggestionFor(widget.session);

  /// Whether Claude's questions were in the place of the box when this was
  /// last built.
  bool _asked = false;

  /// The menu of commands is always in the overlay, and is empty when
  /// there is nothing to offer.
  final _menu = OverlayPortalController();
  final _fieldLink = LayerLink();

  /// What is typed of a command's name, when that is all that is in the
  /// box.
  String? _query;

  /// The index, among the commands offered, of the one that is picked.
  int _picked = 0;

  /// Whether Escape closed the menu. It stays closed until the box holds
  /// something other than the start of a command.
  bool _menuClosed = false;

  /// The commands that what is typed can be completed to: those in the
  /// menu, which is not shown when there are none.
  List<SlashCommand> get _offered {
    final query = _query;
    if (query == null || _menuClosed) return const [];
    final commands = widget.agent.commandsFor(widget.projectDir);
    return matchingCommands([
      ...commands,
      if (!commands.any((c) => c.name == Composer.rewindCommand.name))
        Composer.rewindCommand,
    ], query);
  }

  /// Whether the panel of `/rewind` is in the place of the box.
  bool _rewinding = false;

  /// Closes the panel of `/rewind`. When the conversation was rewound to
  /// before [point], its prompt is put in the box, to be changed and sent
  /// again.
  void _rewound(RewindPoint? point) {
    setState(() => _rewinding = false);
    if (point != null) _field.setTextAtEnd(point.text);
    // The box that comes back is a new one.
    _focusSoon();
  }

  void _agentChanged() => setState(() {});

  void _typed() {
    final query = commandQuery(_field.text);
    if (query != _query) {
      // The commands are asked for again whenever one is begun, as skills
      // come and go.
      if (_query == null) _loadCommands();
      if (query == null) _menuClosed = false;
      _query = query;
      _picked = 0;
    }
    _reportTyped();
    setState(() {});
  }

  void _reportTyped() => widget.onTyped?.call(
    widget.session,
    _field.text.isNotEmpty || _images.isNotEmpty,
  );

  void _loadCommands() {
    final projectDir = widget.projectDir;
    if (projectDir != null) widget.agent.loadCommands(projectDir);
  }

  void _pick(int step) {
    final count = _offered.length;
    if (count > 0) setState(() => _picked = (_picked + step) % count);
  }

  /// Puts [command] in the box, with a space after it for what it takes.
  void _complete(SlashCommand command) =>
      _field.setTextAtEnd('/${command.name} ');

  void _completePicked() => _complete(_offered[_picked]);

  /// Enter completes the command that is picked, and sends it when it is
  /// already what is in the box.
  void _enter() {
    final offered = _offered;
    if (offered.isEmpty || _field.text == '/${offered[_picked].name}') {
      _send();
    } else {
      _completePicked();
    }
  }

  /// Within how long of the first Escape the second is one of a pair.
  static const _escapePair = Duration(milliseconds: 800);

  /// When Escape was last pressed in the box by itself.
  DateTime? _escaped;

  /// Escape pressed twice empties the box, and in an empty box rewinds, as
  /// in Claude Code. The first of the two is left to whatever else acts on
  /// Escape. It does not stop Claude, which would be too easy to do by
  /// accident: the button beside the box does.
  KeyEventResult _escape(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    final now = DateTime.now();
    final before = _escaped;
    if (before == null || now.difference(before) > _escapePair) {
      _escaped = now;
      return KeyEventResult.ignored;
    }
    _escaped = null;
    if (_field.text.isNotEmpty || _images.isNotEmpty) {
      _field.clear();
      setState(() => _images = const []);
    } else if (widget.canSend) {
      setState(() => _rewinding = true);
    }
    return KeyEventResult.handled;
  }

  void _send() {
    final text = _field.text.trim();
    // Enter in an empty box does not send the suggestion.
    if (text.isEmpty && _images.isEmpty || !widget.canSend) return;
    if (text == '/${Composer.rewindCommand.name}') {
      _field.clear();
      setState(() => _rewinding = true);
      return;
    }
    widget.onSend(text, [for (final image in _images) image.bytes]);
    _field.clear();
    setState(() => _images = const []);
  }

  static const _fieldKey = ValueKey('field');

  /// The images that are attached to the prompt.
  List<EntryImage> get _images => _attached;
  set _images(List<EntryImage> images) {
    _attached = images;
    _reportTyped();
  }

  List<EntryImage> _attached = const [];

  /// Puts the text on the clipboard in the box, as a paste does. When there
  /// is none, attaches the image on the clipboard, if there is one. Cells
  /// copied from a spreadsheet are both, and are wanted as text.
  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (!mounted) return;
    if (text != null && text.isNotEmpty) {
      _field.insert(text);
      return;
    }
    Uint8List? image;
    try {
      image = await Composer.clipboard.invokeMethod<Uint8List>('image');
    } on PlatformException {
      // As when there is no image.
    } on MissingPluginException {
      // The same.
    }
    if (image == null || !mounted) return;
    setState(() => _images = [..._images, EntryImage.of(image!)]);
  }

  void _detach(EntryImage image) =>
      setState(() => _images = [..._images]..remove(image));

  void _takeSuggestion() {
    final suggestion = _suggestion;
    if (suggestion != null) _field.setTextAtEnd(suggestion);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final agent = widget.agent;
    final problem = agent.problem;
    final notice = agent.notice;
    final suggestion = _suggestion;
    final empty = _field.text.isEmpty;
    // What Claude does and asks in another session is shown there.
    final turn = agent.turnFor(widget.session);
    final questions = agent.questionsFor(widget.session);
    final tasks = agent.backgroundTasksIn(widget.session);
    // The box that comes back when the questions are answered is a new one,
    // which takes the keyboard as the first did.
    if (_asked && questions == null) _focusSoon();
    _asked = questions != null;
    return Material(
      color: colors.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: conversationMargin,
              vertical: 10,
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: conversationMaxWidth,
                ),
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
                    if (widget.notice case final notice?)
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
                    _BackgroundTasks(tasks),
                    // What stops Claude stands beside the box, at its foot.
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: questions != null
                              ? QuestionPanel(
                                  // Its state is of these questions and no
                                  // others.
                                  key: ObjectKey(questions),
                                  questions: questions,
                                  onAnswer: (answers) =>
                                      agent.answer(widget.session, answers),
                                  onDismiss: () =>
                                      agent.dismissQuestions(widget.session),
                                )
                              : _rewinding
                              ? RewindPanel(
                                  rewinder: widget.rewinder,
                                  onDone: _rewound,
                                )
                              : _buildField(suggestion, empty),
                        ),
                        if (agent.canInterrupt(widget.session))
                          Padding(
                            padding: const EdgeInsets.only(left: 8),
                            child: _StopButton(
                              background: tasks.isNotEmpty,
                              onStop: () => agent.interrupt(widget.session),
                            ),
                          ),
                      ],
                    ),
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
    final colors = Theme.of(context).colorScheme;
    final offered = _offered;
    if (_picked >= offered.length) _picked = 0;
    final field = KeyedSubtree(
      // The box stays the one it is, and keeps the keyboard, when the
      // images come over it.
      key: _fieldKey,
      // These are found before the keys reach the box, or the page,
      // which would move the keyboard to the next control for Tab.
      // An Escape that closes the menu does not come this far.
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _escape,
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.enter): _enter,
            const SingleActivator(LogicalKeyboardKey.numpadEnter): _enter,
            if (offered.isNotEmpty) ...{
              const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                  _pick(1),
              const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                  _pick(-1),
              const SingleActivator(LogicalKeyboardKey.tab): _completePicked,
              const SingleActivator(LogicalKeyboardKey.escape): () =>
                  setState(() => _menuClosed = true),
            },
            if (empty && _images.isNotEmpty)
              const SingleActivator(LogicalKeyboardKey.backspace): () =>
                  _detach(_images.last),
            if (empty && suggestion != null) ...{
              const SingleActivator(LogicalKeyboardKey.tab): _takeSuggestion,
              const SingleActivator(LogicalKeyboardKey.arrowRight):
                  _takeSuggestion,
            },
          },
          // The menu is as wide as the box, and stands on it.
          child: LayoutBuilder(
            builder: (context, box) => OverlayPortal(
              controller: _menu,
              overlayChildBuilder: (context) => offered.isEmpty
                  ? const SizedBox.shrink()
                  : CompositedTransformFollower(
                      link: _fieldLink,
                      showWhenUnlinked: false,
                      targetAnchor: Alignment.topLeft,
                      followerAnchor: Alignment.bottomLeft,
                      offset: const Offset(0, -4),
                      child: Align(
                        alignment: Alignment.bottomLeft,
                        child: SizedBox(
                          width: box.maxWidth,
                          // A click in the menu is not one outside the
                          // box, which would take the keyboard from it.
                          child: TextFieldTapRegion(
                            child: CommandMenu(
                              commands: offered,
                              selected: _picked,
                              onPick: _complete,
                            ),
                          ),
                        ),
                      ),
                    ),
              child: CompositedTransformTarget(
                link: _fieldLink,
                // A paste in the box is done here, for it to take images.
                child: Actions(
                  actions: {
                    PasteTextIntent: CallbackAction<PasteTextIntent>(
                      onInvoke: (_) => _paste(),
                    ),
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
                      // The box looks the same when it has the keyboard,
                      // which it has most of the time.
                      focusedBorder: OutlineInputBorder(
                        borderSide: BorderSide(color: colors.outline),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_images.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final image in _images)
                  _Attached(image, onRemove: () => _detach(image)),
              ],
            ),
          ),
        field,
      ],
    );
  }
}

/// An image that is attached to the prompt, small, with a button on its
/// corner that takes it off.
class _Attached extends StatelessWidget {
  const _Attached(this.image, {required this.onRemove});

  final EntryImage image;
  final VoidCallback onRemove;

  static const _height = 64.0;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final width = image.width, height = image.height;
    // As wide as the image is at this height, within reason, and known
    // before the image is decoded.
    final shownWidth = width != null && height != null && height > 0
        ? (width * _height / height).clamp(32.0, 160.0)
        : _height;
    return Stack(
      children: [
        Container(
          width: shownWidth,
          height: _height,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: colors.outlineVariant),
          ),
          child: Image.memory(
            image.bytes,
            cacheHeight: 128,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => const Center(child: Text('[image]')),
          ),
        ),
        Positioned(
          top: 2,
          right: 2,
          child: Tooltip(
            message: 'Remove the image',
            child: Material(
              color: colors.surfaceContainerHighest.withValues(alpha: 0.9),
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onRemove,
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(Icons.close, size: 24),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// What Claude has left running in the background of the session, a line
/// for each, over the box. Nothing when there is none.
class _BackgroundTasks extends StatelessWidget {
  const _BackgroundTasks(this.tasks);

  final List<BackgroundTask> tasks;

  /// How many of the [tasks] have a line of their own. The rest are counted
  /// on one more line.
  static const shown = 4;

  @override
  Widget build(BuildContext context) {
    if (tasks.isEmpty) return const SizedBox.shrink();
    final style = monoStyle.copyWith(
      fontSize: 11,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 5, left: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final line in [
            for (final task in tasks.take(shown))
              '${task.subagent ? 'Subagent' : 'Command'} in the '
                  'background  ·  ${task.description}',
            if (tasks.length > shown)
              'and ${tasks.length - shown} more in the background',
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Text(
                line,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
        ],
      ),
    );
  }
}

/// What stops Claude, and what it has left running in the background,
/// which there is when [background].
class _StopButton extends StatelessWidget {
  const _StopButton({required this.background, required this.onStop});

  final bool background;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Tooltip(
      message: background
          ? 'Stop what Claude is doing, and what runs in the background'
          : 'Stop what Claude is doing',
      child: OutlinedButton.icon(
        onPressed: onStop,
        icon: const Icon(Icons.stop, size: 16),
        label: const Text('Interrupt'),
        style: OutlinedButton.styleFrom(
          foregroundColor: colors.onSurfaceVariant,
          // As tall as the box of one line.
          minimumSize: const Size(0, _height),
          maximumSize: const Size(double.infinity, _height),
          // The theme's would make it lower.
          visualDensity: VisualDensity.standard,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          textStyle: const TextStyle(fontSize: 13),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
          side: BorderSide(color: colors.outline),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
    );
  }

  static const _height = 35.0;
}

/// How long Claude has been asked for an answer of which nothing has come,
/// for the prompt that was sent last, once that is long enough to wonder
/// about. An answer begins within a second or two most of the time, and
/// nothing is said of that: the line would come and go with every call of a
/// tool, and move the page each time.
class _TurnTimes extends StatefulWidget {
  const _TurnTimes({super.key, required this.turn});

  final LiveTurn turn;

  @override
  State<_TurnTimes> createState() => _TurnTimesState();
}

class _TurnTimesState extends State<_TurnTimes> {
  /// From this long on, the time is shown, and from this long on it is
  /// drawn to be noticed.
  static const _shown = Duration(seconds: 3);
  static const _slow = Duration(seconds: 10);

  /// Draws the time again when it is next to be shown or has counted up.
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _count();
  }

  @override
  void didUpdateWidget(_TurnTimes old) {
    super.didUpdateWidget(old);
    // Whether Claude is waited for changes with what comes of the turn.
    _count();
  }

  /// Nothing is drawn, and so nothing counted, until the time is shown.
  void _count() {
    _tick?.cancel();
    _tick = null;
    final waiting = widget.turn.waiting;
    if (waiting == null) return;
    _tick = Timer(
      waiting < _shown ? _shown - waiting : const Duration(milliseconds: 100),
      () {
        setState(() {});
        _count();
      },
    );
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final waiting = widget.turn.waiting;
    if (waiting == null || waiting < _shown) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 5, left: 2),
      child: Text(
        'Waiting for Claude… '
        '${(waiting.inMilliseconds / 1000).toStringAsFixed(1)} s',
        style: monoStyle.copyWith(
          fontSize: 11,
          color: waiting >= _slow ? colors.tertiary : colors.onSurfaceVariant,
        ),
      ),
    );
  }
}
