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

/// Something that Claude has left running in the background of a session,
/// such as a command or a subagent.
class BackgroundTask {
  const BackgroundTask(this.id, this.description, {required this.subagent});

  /// What Claude Code names it by.
  final String id;

  /// What Claude said it is for.
  final String description;

  /// Whether it is a subagent, and not a command.
  final bool subagent;
}

/// Sends prompts to Claude, through the sidecar, and holds what comes back
/// for the one that was sent last in each session. A session takes one
/// prompt at a time, and any number of sessions can be at work at once.
///
/// The sidecar keeps a Claude Code for each session that a prompt was sent
/// to, which takes the prompts that follow. It is stopped from here when
/// the session has been left alone for [idle].
class Agent extends ChangeNotifier {
  Agent({
    this._start = NodeSidecar.start,
    this.idle = const Duration(minutes: 10),
  });

  final StartSidecar _start;

  /// How long a session goes with nothing done in it before its Claude
  /// Code is stopped. It is not stopped while the session is the one shown,
  /// or has work running in the background, and the time is counted from
  /// when neither is so.
  final Duration idle;

  /// The Claude Code of each session that has one, by the session's id.
  final _open = <String, _ClaudeCode>{};

  /// How many Claude Codes have been asked for, which numbers them.
  var _codes = 0;

  Timer? _idleTimer;

  /// The path of the session that the page shows.
  String? _shown;

  /// Says which session the page shows, whose Claude Code is kept.
  void show(String? path) {
    if (path == _shown) return;
    _shown = path;
    _closeIdle();
  }

  /// What Claude has left running in the background in the session at
  /// [path], such as commands and subagents, the oldest first.
  List<BackgroundTask> backgroundTasksIn(String? path) =>
      _open[_turns[path]?.session.id]?.tasks ?? const [];

  /// Stops the Claude Code of each session that has been left alone for
  /// long enough, and looks again when the next one will have been. It is
  /// called whenever a session comes to be in use or is no longer, and so
  /// notes from when each is left alone.
  void _closeIdle() {
    _idleTimer?.cancel();
    _idleTimer = null;
    if (_disposed) return;
    final now = DateTime.now();
    Duration? next;
    for (final MapEntry(key: id, value: code) in _open.entries.toList()) {
      if (code.path == _shown || canInterrupt(code.path)) {
        code.idleSince = null;
        continue;
      }
      final left = idle - now.difference(code.idleSince ??= now);
      if (left <= Duration.zero) {
        _close(id);
      } else if (next == null || left < next) {
        next = left;
      }
    }
    if (next != null) _idleTimer = Timer(next, _closeIdle);
  }

  /// Has the Claude Code of the session with [id] stopped, if it has one:
  /// at once when [now], and otherwise when it has written what it is
  /// writing.
  ///
  /// What it says from then on is not heard: it is no longer in [_open],
  /// and the session may get another before it has stopped.
  void _close(String id, {bool now = false}) {
    final code = _open.remove(id);
    if (code == null) return;
    _sidecar?.send({
      'type': 'close',
      'session': id,
      'code': code.id,
      if (now) 'now': true,
    });
  }

  Sidecar? _sidecar;
  Future<void>? _starting;
  bool _disposed = false;

  /// The prompt that was sent last in each session, by the session's path.
  final _turns = <String, LiveTurn>{};

  /// The prompt that was sent last in the session at [path], and its
  /// replies, with what Claude has said since by itself. It is kept when
  /// Claude has finished, until another prompt is sent there.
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

  /// What Claude has asked in the session at [path] and waits to have
  /// answered.
  Questions? questionsFor(String? path) => _turns[path]?.questions;

  /// What Claude expects to be said next in the session at [path], if it
  /// has said.
  String? suggestionFor(String? path) => _turns[path]?.suggestion;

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

  /// Forgets the prompt that was sent last in the session at [path], and
  /// its replies, which a rewind of the session has left behind. Returns
  /// false when Claude is at work there, and nothing is forgotten.
  ///
  /// The Claude Code of the session is stopped, and what it has running in
  /// the background with it: it knows what was left behind, and would write
  /// to the end of the transcript if it went on.
  bool forget(String path) {
    if (busyIn(path)) return false;
    final turn = _turns.remove(path);
    if (turn != null) {
      _close(turn.session.id, now: true);
      _notifyNow();
    }
    return true;
  }

  /// Whether anything can be stopped in the session at [path]: Claude is
  /// at work there, or has left something running in the background.
  bool canInterrupt(String? path) =>
      busyIn(path) || backgroundTasksIn(path).isNotEmpty;

  /// Stops what Claude is doing in the session at [path], and all that it
  /// has left running in the background. Its reply ends where it is, and
  /// the next prompt goes on from there. Claude is told of what was stopped
  /// in the background, and may say so.
  void interrupt(String? path) {
    final turn = _turns[path];
    if (turn == null) return;
    if (turn.running) turn.interrupt();
    final id = turn.session.id;
    final code = _open[id];
    if (code == null) return;
    final to = {'session': id, 'code': code.id};
    if (turn.running) _sidecar?.send({'type': 'interrupt', ...to});
    for (final task in code.tasks) {
      _sidecar?.send({'type': 'stopTask', ...to, 'task': task.id});
    }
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
  /// PNG files. The conversation goes on from the line of the transcript
  /// with the id [resumeAt], if one is given, and what came after that line
  /// is left behind: a rewind. Otherwise it goes on from its end.
  ///
  /// When [fresh], the session is one that Claude Code does not have yet,
  /// and is started with the id of [session].
  Future<void> send(
    SessionInfo session,
    String text, {
    List<Uint8List> images = const [],
    String? resumeAt,
    bool fresh = false,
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
      // A rewind is what a Claude Code is started with.
      if (resumeAt != null) _close(session.id, now: true);
      final code = _open[session.id] ??= _ClaudeCode(++_codes, session.path);
      code.idleSince = null;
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
        'code': code.id,
        if (fresh) 'fresh': true,
        'resumeAt': ?resumeAt,
      });
      return;
    }
    _notifyNow();
  }

  /// Answers the questions of the session at [path], with the answer to
  /// each by its text.
  void answer(String? path, Map<String, String> answers) {
    final questions = _takeQuestions(path);
    if (questions == null) return;
    _reply(questions.request, questions.answer(answers));
    _notifyNow();
  }

  /// Leaves the questions of the session at [path] without an answer.
  void dismissQuestions(String? path) {
    final questions = _takeQuestions(path);
    if (questions == null) return;
    _deny(questions.request, 'The user dismissed the question.');
    _notifyNow();
  }

  /// The questions of the session at [path], which are then no longer
  /// waiting.
  Questions? _takeQuestions(String? path) {
    final turn = _turns[path];
    final questions = turn?.questions;
    turn?.questions = null;
    return questions;
  }

  /// Stops the sidecar, and with it whatever Claude is doing.
  void stop() {
    _sidecar?.kill();
    _forgetSidecar();
  }

  /// What was asked of the sidecar that is gone will not be answered, and
  /// every Claude Code that it had is gone with it.
  void _forgetSidecar() {
    _sidecar = null;
    _starting = null;
    _commandsAsked.clear();
    _usageAsked.clear();
    _open.clear();
    _idleTimer?.cancel();
    _idleTimer = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _notifyTimer?.cancel();
    _idleTimer?.cancel();
    stop();
    super.dispose();
  }

  void _handle(Map<String, dynamic> message) {
    final session = message['session'];
    final code = _open[session];
    if (_ofClaudeCode.contains(message['type']) &&
        message['code'] != code?.id) {
      // It is of a Claude Code that was told to stop, and the session may
      // have another by now. Nobody is there to answer what it asks.
      final request = message['request'];
      if (message['type'] == 'ask' && request != null) {
        _deny(request, 'This Claude Code was told to stop.');
      }
      return;
    }
    // What a Claude Code says is of the prompt that was sent last in its
    // session, or follows from it.
    final turn = _turns[code?.path];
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
        if (sdkMessage is! Map<String, dynamic>) return;
        if (sdkMessage['type'] == 'system' &&
            sdkMessage['subtype'] == 'background_tasks_changed') {
          return _tasksChanged(code, sdkMessage['tasks']);
        }
        if (turn == null) return;
        // The suggestion comes after Claude has finished. One that comes
        // when the next prompt has been sent is of the prompt before.
        if (sdkMessage['type'] == 'prompt_suggestion') {
          final text = sdkMessage['suggestion'];
          if (turn.running || text is! String || text.trim().isEmpty) return;
          turn.suggestion = text.trim();
          return _notifyNow();
        }
        final was = turn.running;
        final changed = turn.add(sdkMessage);
        if (was != turn.running) _worked(turn);
        if (!changed) return;
        if (sdkMessage['type'] == 'stream_event') {
          _notifySoon();
        } else {
          _notifyNow();
        }
      case 'ask':
        final request = message['request'];
        if (request == null) return;
        // A turn that is over has nobody to show its questions to.
        final questions =
            turn != null && turn.running && message['tool'] == 'AskUserQuestion'
            ? Questions.parse(request, message['input'])
            : null;
        if (turn == null || questions == null) {
          // Auto mode asks when it will no longer decide by itself.
          _deny(request, 'tncode cannot ask the user for permission yet.');
        } else {
          turn.questions = questions;
          _notifyNow();
        }
      case 'commands':
        final cwd = message['cwd'];
        _commandsAsked.remove(cwd);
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
      case 'error':
        _end(turn, '${message['message']}');
        _notifyNow();
      case 'closed':
        // It stopped by itself, and whatever it was doing with it.
        _open.remove(session);
        _end(turn);
        _notifyNow();
    }
  }

  /// The kinds of message that are of one Claude Code, and say which.
  static const _ofClaudeCode = {
    'message',
    'ask',
    'settings',
    'error',
    'closed',
  };

  /// Ends [turn], if Claude is at work on it, because its Claude Code broke
  /// or stopped, with [failure] as the reason if one is known.
  void _end(LiveTurn? turn, [String? failure]) {
    if (turn == null || !turn.running) return;
    turn.end(failure);
    // What Claude did before then is in the context.
    loadUsage(turn.session);
  }

  /// Takes the list of what [code] has running in the background, which
  /// it gives whole whenever it changes.
  void _tasksChanged(_ClaudeCode? code, Object? tasks) {
    if (code == null || tasks is! List) return;
    code.tasks = [
      for (final task in tasks)
        // What only watches is not work.
        if (task is Map && task['ambient'] != true)
          if (task['task_id'] case final String id)
            BackgroundTask(id, switch (task['description']) {
              final String text when text.trim().isNotEmpty => text.trim(),
              _ => '${task['task_type'] ?? 'Task'}',
            }, subagent: task['task_type'] == 'local_agent'),
    ];
    _closeIdle();
    _notifyNow();
  }

  /// Claude has gone to work on [turn] by itself, or has finished.
  void _worked(LiveTurn turn) {
    _closeIdle();
    // The prompt and its replies are in the context now.
    if (!turn.running) loadUsage(turn.session);
  }

  void _exited(String reason) {
    _forgetSidecar();
    // A sidecar that could not start has said why before it stopped.
    _problem ??= 'The sidecar stopped ($reason). Sending starts it again.';
    for (final turn in _turns.values) {
      turn.end('The sidecar stopped ($reason)');
    }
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

/// The Claude Code of a session, which the sidecar keeps.
class _ClaudeCode {
  _ClaudeCode(this.id, this.path);

  /// What the sidecar is told of it by, and says of it by. The Claude Code
  /// that a session gets after this one has another.
  final int id;

  /// The path of its session.
  final String path;

  /// What it has running in the background, the oldest first.
  List<BackgroundTask> tasks = const [];

  /// Since when its session has been left alone. Null while it is in use.
  DateTime? idleSince;
}
