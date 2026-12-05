import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'commands.dart';
import 'live_turn.dart';
import 'paths.dart';
import 'questions.dart';
import 'sessions.dart';
import 'sidecar.dart';
import 'usage.dart';

/// Sends prompts to Claude, through the sidecar, and holds what comes back
/// for the one that was sent last in each session. A session takes one
/// prompt at a time, and any number of sessions can be at work at once.
class Agent extends ChangeNotifier {
  Agent({this._start = NodeSidecar.start});

  final StartSidecar _start;
  Sidecar? _sidecar;
  Future<void>? _starting;
  bool _disposed = false;

  /// The prompt that was sent last in each session, by the session's path.
  final _turns = <String, LiveTurn>{};

  /// The prompt that was sent last in the session at [path], and its
  /// replies. It is kept when Claude has finished, until another prompt is
  /// sent there.
  LiveTurn? turnFor(String? path) => _turns[path];

  /// Whether Claude is at work in the session at [path], so that nothing
  /// can be sent there.
  bool busyIn(String? path) => _turns[path]?.running ?? false;

  /// Why nothing can be sent, when the sidecar could not start or stopped.
  /// Sending tries to start it again.
  String? get problem => _problem;
  String? _problem;

  /// What to know that does not stop anything from being sent: that the
  /// Agent SDK was made for another version of Claude Code than the one in
  /// use.
  String? get notice => _notice;
  String? _notice;

  /// What Claude has asked in each session and waits to have answered.
  final _questions = <String, Questions>{};

  /// What Claude has asked in the session at [path] and waits to have
  /// answered.
  Questions? questionsFor(String? path) => _questions[path];

  /// What Claude expects to be said next in each session.
  final _suggestions = <String, String>{};

  /// What Claude expects to be said next in the session at [path], if it
  /// has said.
  String? suggestionFor(String? path) => _suggestions[path];

  /// How full the context of each session is, as far as it has been asked.
  final _contexts = <String, ContextUsage>{};

  /// The model and effort of each session, as last reported by the sidecar.
  final _settings = <String, SessionSettings>{};

  /// The path of each session whose usage has been asked for and not come
  /// yet, by the session's id.
  final _usageAsked = <String, String>{};

  /// How full the context of the session at [path] is, if [loadUsage] has
  /// had an answer for it.
  ContextUsage? contextFor(String? path) => _contexts[path];

  /// The model and effort of the session at [path], if known.
  SessionSettings? settingsFor(String? path) => _settings[path];

  /// How much of the plan's limits is used, as of the last answer that
  /// [loadUsage] had.
  PlanUsage? get plan => _plan;
  PlanUsage? _plan;

  /// Asks the sidecar how full the context of [session] is and how much of
  /// the plan's limits is used. What is known stays until the answer comes.
  /// The sidecar is not started for it.
  Future<void> loadUsage(SessionInfo session) async {
    if (_starting == null || _usageAsked.containsKey(session.id)) return;
    _usageAsked[session.id] = session.path;
    await _starting;
    final sidecar = _sidecar;
    if (sidecar == null || !Directory(session.projectDir).existsSync()) {
      _usageAsked.remove(session.id);
    } else {
      sidecar.send({
        'type': 'usage',
        'cwd': session.projectDir,
        'session': session.id,
      });
    }
  }

  /// The line of the transcript that the next prompt of each session goes
  /// on from, for a session that has been rewound and not sent to since.
  final _resumeAt = <String, String>{};

  /// For each session that has been rewound, from when to when the prompts
  /// were sent that were left behind.
  final _leftBehind = <String, List<(DateTime, DateTime)>>{};

  /// Whether a prompt of the session at [path] that was sent at [time] has
  /// been left behind by a rewind made here. The transcript holds such a
  /// prompt as before, until the next one is sent.
  bool leftBehind(String? path, DateTime? time) =>
      time != null &&
      (_leftBehind[path] ?? const []).any(
        (range) => !time.isBefore(range.$1) && time.isBefore(range.$2),
      );

  /// Has the conversation of [session] go on from before [point] was sent:
  /// that prompt and all since are left behind, and Claude knows nothing of
  /// them when the next prompt is sent. Returns false when that cannot be
  /// done: while Claude is at work, and for a prompt that follows nothing.
  bool rewindConversation(SessionInfo session, RewindPoint point) {
    final parent = point.parent;
    final time = point.time;
    if (busyIn(session.path) || parent == null || time == null) return false;
    _resumeAt[session.path] = parent;
    (_leftBehind[session.path] ??= []).add((time, DateTime.now()));
    // The prompt that was sent last from here is one of those left behind.
    _turns.remove(session.path);
    _suggestions.remove(session.path);
    _notifyNow();
    return true;
  }

  /// The slash commands of each project that has been asked about, by its
  /// directory.
  final _commands = <String, List<SlashCommand>>{};

  /// The projects whose commands have been asked for and not come yet.
  final _commandsAsked = <String>{};

  /// The slash commands that Claude Code has in [projectDir], as far as
  /// they are known: none until [loadCommands] has had its answer.
  List<SlashCommand> commandsFor(String? projectDir) =>
      _commands[projectDir] ?? const [];

  /// Asks the sidecar for the slash commands in [projectDir]. Those known
  /// from the time before stay until the answer comes.
  Future<void> loadCommands(String projectDir) async {
    if (!_commandsAsked.add(projectDir)) return;
    await start();
    final sidecar = _sidecar;
    if (sidecar == null || !Directory(projectDir).existsSync()) {
      _commandsAsked.remove(projectDir);
    } else {
      sidecar.send({'type': 'commands', 'cwd': projectDir});
    }
  }

  /// Text arrives many times a second. The listeners are told of it this
  /// often, so that the page does not lay its markdown out for each word.
  static const _streamInterval = Duration(milliseconds: 80);
  Timer? _notifyTimer;

  /// Starts the sidecar, if it is not running, so that what is wrong with
  /// it is known before anything is sent.
  Future<void> start() => _starting ??= _startSidecar();

  Future<void> _startSidecar() async {
    try {
      final sidecar = await _start(onMessage: _handle, onExit: _exited);
      if (_disposed) return sidecar.kill();
      _sidecar = sidecar;
    } on SidecarException catch (error) {
      _starting = null;
      _problem = error.message;
      _notifyNow();
    }
  }

  /// Sends [text] as the next prompt of [session], with [images], which are
  /// PNG files.
  Future<void> send(
    SessionInfo session,
    String text, {
    List<Uint8List> images = const [],
  }) async {
    if (busyIn(session.path)) return;
    final known = _settings[session.path];
    final turn = _turns[session.path] = LiveTurn(
      session,
      text,
      images: images,
      model: known?.model ?? _contexts[session.path]?.model,
      effort: known?.effort,
    );
    _suggestions.remove(session.path);
    _problem = null;
    _notifyNow();

    await start();
    final sidecar = _sidecar;
    if (sidecar == null) {
      turn.end(_problem ?? 'The sidecar is not running');
    } else if (!Directory(session.projectDir).existsSync()) {
      turn.end(
        'The directory of this session, ${shortenHome(session.projectDir)}, '
        'is not there',
      );
    } else {
      sidecar.send({
        'type': 'send',
        'prompt': turn.id,
        'text': text,
        if (images.isNotEmpty)
          'images': [
            for (final image in images)
              {'mediaType': 'image/png', 'data': base64Encode(image)},
          ],
        'cwd': session.projectDir,
        'session': session.id,
        'resumeAt': ?_resumeAt[session.path],
      });
      return;
    }
    _notifyNow();
  }

  /// Answers the questions of the session at [path], with the answer to
  /// each by its text.
  void answer(String? path, Map<String, String> answers) {
    final questions = _questions.remove(path);
    if (questions == null) return;
    _reply(questions.request, questions.answer(answers));
    _notifyNow();
  }

  /// Leaves the questions of the session at [path] without an answer.
  void dismissQuestions(String? path) {
    final questions = _questions.remove(path);
    if (questions == null) return;
    _deny(questions.request, 'The user dismissed the question.');
    _notifyNow();
  }

  /// Stops the sidecar, and with it whatever Claude is doing.
  void stop() {
    _sidecar?.kill();
    _sidecar = null;
    _starting = null;
    _commandsAsked.clear();
    _usageAsked.clear();
  }

  @override
  void dispose() {
    _disposed = true;
    _notifyTimer?.cancel();
    stop();
    super.dispose();
  }

  void _handle(Map<String, dynamic> message) {
    // Messages for the prompt before of a session can come late.
    final turn = _turns.values
        .where((turn) => turn.id == message['prompt'])
        .firstOrNull;
    switch (message['type']) {
      case 'ready':
        _problem = null;
        final has = message['claudeVersion'];
        final wants = message['sdkMadeFor'];
        _notice = has is String && wants is String && has != wants
            ? 'The Agent SDK of the sidecar was made for Claude Code $wants, '
                  'and claude is $has. To match them, run tool/sync-sdk and '
                  'start the app again.'
            : null;
        _notifyNow();
      case 'fatal':
        _problem = '${message['message']}';
        _notifyNow();
      case 'message':
        final sdkMessage = message['message'];
        if (turn == null || sdkMessage is! Map<String, dynamic>) return;
        // The suggestion comes after Claude has finished.
        if (sdkMessage['type'] == 'prompt_suggestion') {
          final text = sdkMessage['suggestion'];
          if (text is! String || text.trim().isEmpty) return;
          _suggestions[turn.session.path] = text.trim();
          return _notifyNow();
        }
        final changed = turn.add(sdkMessage);
        // Claude Code has started from where the session was rewound to, and
        // writes what follows there.
        if (turn.startup != null) _resumeAt.remove(turn.session.path);
        if (!changed) return;
        if (!turn.running) _questions.remove(turn.session.path);
        if (sdkMessage['type'] == 'stream_event') {
          _notifySoon();
        } else {
          _notifyNow();
        }
      case 'ask':
        final request = message['request'];
        if (request == null) return;
        final questions = turn != null && message['tool'] == 'AskUserQuestion'
            ? Questions.parse(request, message['input'])
            : null;
        if (questions == null) {
          // Auto mode asks when it will no longer decide by itself.
          _deny(request, 'tncode cannot ask the user for permission yet.');
        } else {
          _questions[turn!.session.path] = questions;
          _notifyNow();
        }
      case 'commands':
        _commandsAsked.remove(message['cwd']);
        final cwd = message['cwd'];
        final commands = message['commands'];
        if (cwd is! String || commands is! List) return;
        _commands[cwd] = SlashCommand.parseAll(commands);
        _notifyNow();
      case 'usage':
        final path = _usageAsked.remove(message['session']);
        final context = ContextUsage.parse(message['context']);
        final plan = PlanUsage.parse(message['usage']);
        final settings = SessionSettings.parse(message['settings']);
        if (path != null && context != null) _contexts[path] = context;
        if (path != null && settings != null) _settings[path] = settings;
        if (plan != null) _plan = plan;
        _notifyNow();
      case 'settings':
        final settings = SessionSettings.parse(message['settings']);
        if (turn == null || settings == null) return;
        _settings[turn.session.path] = settings;
        if (turn.applySettings(settings)) _notifyNow();
      case 'done':
        _ended(turn, null);
        // The prompt and its replies are in the context now.
        if (turn != null) loadUsage(turn.session);
      case 'error':
        _ended(turn, '${message['message']}');
        if (turn != null) loadUsage(turn.session);
    }
  }

  void _exited(String reason) {
    _sidecar = null;
    _starting = null;
    _commandsAsked.clear();
    _usageAsked.clear();
    // A sidecar that could not start has said why before it stopped.
    _problem ??= 'The sidecar stopped ($reason). Sending starts it again.';
    for (final turn in _turns.values) {
      turn.end('The sidecar stopped ($reason)');
    }
    _questions.clear();
    _notifyNow();
  }

  void _ended(LiveTurn? turn, String? failure) {
    turn?.end(failure);
    if (turn != null) _questions.remove(turn.session.path);
    _notifyNow();
  }

  void _reply(Object request, Map<String, Object?> result) =>
      _sidecar?.send({'type': 'reply', 'request': request, 'result': result});

  void _deny(Object request, String why) =>
      _reply(request, {'behavior': 'deny', 'message': why});

  void _notifySoon() {
    _notifyTimer ??= Timer(_streamInterval, _notifyNow);
  }

  void _notifyNow() {
    _notifyTimer?.cancel();
    _notifyTimer = null;
    if (!_disposed) notifyListeners();
  }
}
