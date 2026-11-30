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

/// Sends prompts to Claude, through the sidecar, and holds what comes back
/// for the one that was sent last. One prompt is sent at a time.
class Agent extends ChangeNotifier {
  Agent({this._start = NodeSidecar.start});

  final StartSidecar _start;
  Sidecar? _sidecar;
  Future<void>? _starting;
  bool _disposed = false;

  /// The prompt that was sent last and its replies. It is kept when Claude
  /// has finished, until another prompt is sent.
  LiveTurn? get turn => _turn;
  LiveTurn? _turn;

  /// Whether Claude is at work on [turn], so that nothing can be sent.
  bool get busy => _turn?.running ?? false;

  /// Why nothing can be sent, when the sidecar could not start or stopped.
  /// Sending tries to start it again.
  String? get problem => _problem;
  String? _problem;

  /// What to know that does not stop anything from being sent: that the
  /// Agent SDK was made for another version of Claude Code than the one in
  /// use.
  String? get notice => _notice;
  String? _notice;

  /// What Claude has asked and waits to have answered.
  Questions? get questions => _questions;
  Questions? _questions;

  /// What Claude expects to be said next, and the session to say it in.
  ({String session, String text})? _suggestion;

  /// What Claude expects to be said next in the session at [path], if it
  /// has said.
  String? suggestionFor(String? path) =>
      _suggestion?.session == path ? _suggestion?.text : null;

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
    if (busy) return;
    final turn = _turn = LiveTurn(session, text, images: images);
    _suggestion = null;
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
      });
      return;
    }
    _notifyNow();
  }

  /// Answers the [questions], with the answer to each by its text.
  void answer(Map<String, String> answers) {
    final questions = _questions;
    if (questions == null) return;
    _reply(questions.request, questions.answer(answers));
    _questions = null;
    _notifyNow();
  }

  /// Leaves the [questions] without an answer.
  void dismissQuestions() {
    final questions = _questions;
    if (questions == null) return;
    _deny(questions.request, 'The user dismissed the question.');
    _questions = null;
    _notifyNow();
  }

  /// Stops the sidecar, and with it whatever Claude is doing.
  void stop() {
    _sidecar?.kill();
    _sidecar = null;
    _starting = null;
    _commandsAsked.clear();
  }

  @override
  void dispose() {
    _disposed = true;
    _notifyTimer?.cancel();
    stop();
    super.dispose();
  }

  void _handle(Map<String, dynamic> message) {
    // Messages for the prompt before can come late.
    final turn = message['prompt'] == _turn?.id ? _turn : null;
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
          _suggestion = (session: turn.session.path, text: text.trim());
          return _notifyNow();
        }
        if (!turn.add(sdkMessage)) return;
        if (!turn.running) _questions = null;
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
          _questions = questions;
          _notifyNow();
        }
      case 'commands':
        _commandsAsked.remove(message['cwd']);
        final cwd = message['cwd'];
        final commands = message['commands'];
        if (cwd is! String || commands is! List) return;
        _commands[cwd] = SlashCommand.parseAll(commands);
        _notifyNow();
      case 'done':
        _ended(turn, null);
      case 'error':
        _ended(turn, '${message['message']}');
    }
  }

  void _exited(String reason) {
    _sidecar = null;
    _starting = null;
    _commandsAsked.clear();
    // A sidecar that could not start has said why before it stopped.
    _problem ??= 'The sidecar stopped ($reason). Sending starts it again.';
    _ended(_turn, 'The sidecar stopped ($reason)');
  }

  void _ended(LiveTurn? turn, String? failure) {
    turn?.end(failure);
    if (turn != null) _questions = null;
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
