import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'conversation.dart';
import 'questions.dart';
import 'sessions.dart';
import 'usage.dart';

/// A prompt sent to Claude from the app and what has come back for it so
/// far, made from the messages of the Agent SDK.
///
/// The transcript of the session gets the same messages, with the same ids,
/// a little later. So the entries made here are the entries that a read of
/// the transcript makes, known sooner, and [among] puts the two together.
/// What only the turn has is the text that is still being written, and what
/// a subagent does.
///
/// Claude can go on after it has finished, with no prompt: when work that
/// it left running, such as a command in the background, is done, Claude
/// Code tells it so and it answers. That belongs to this turn too, which is
/// then [running] again.
class LiveTurn {
  /// [images] are the files of the images that are sent with [text].
  LiveTurn(
    this.session,
    String text, {
    List<Uint8List> images = const [],
    this._model,
    this._effort,
  }) : id = randomUuid() {
    prompt = Entry(
      EntryKind.user,
      text,
      id: '$id/0',
      time: DateTime.now(),
      images: [for (final image in images) EntryImage.of(image)],
    );
  }

  /// The id that the prompt's message is given, in the transcript too.
  final String id;
  final SessionInfo session;

  /// The prompt, which has the id of the entry that the transcript will
  /// hold for it.
  late final Entry prompt;

  /// What has come back, the oldest first.
  List<Entry> get replies {
    if (_stale) _update();
    return _replies;
  }

  List<Entry> _replies = const [];

  /// Whether more has come since [_replies] was made. Text comes many times
  /// between two times that the replies are read, so they are made when
  /// they are read.
  bool _stale = false;

  /// False once Claude has finished, or cannot go on. True again when it
  /// goes on by itself.
  bool get running => _running;
  bool _running = true;

  /// Whether Claude Code has the prompt and has yet to take it.
  bool _queued = false;

  /// Whether Claude was told to stop what it is doing now.
  bool _interrupted = false;

  /// Notes that Claude was told to stop, so that its stopping is not shown
  /// as something that went wrong.
  void interrupt() {
    if (_running) _interrupted = true;
  }

  /// The id of the model answering this turn, if known.
  String? get model => _model;
  String? _model;

  /// The effort level applied to this turn, if known.
  String? get effort => _effort;
  String? _effort;

  /// Updates [model] and [effort] from what the SDK's `getSettings` reported
  /// for this turn. Returns whether either changed.
  bool applySettings(SessionSettings settings) {
    final nextModel = settings.model ?? _model;
    final nextEffort = settings.effort;
    final changed = nextModel != _model || nextEffort != _effort;
    _model = nextModel;
    _effort = nextEffort;
    return changed;
  }

  /// What Claude has asked and waits to have answered. Nothing waits once
  /// the turn is over.
  Questions? questions;

  /// What Claude expects to be said next, which it says when it has
  /// finished.
  String? suggestion;

  /// Runs from when the prompt was sent.
  final _clock = Stopwatch()..start();

  /// How long Claude has been asked for more without any of it having come.
  /// Null when nothing is waited for: before Claude is first asked, while
  /// it writes, while a tool runs, and when the turn is over.
  Duration? get waiting {
    final asked = _asked;
    return asked == null ? null : _clock.elapsed - asked;
  }

  /// When Claude was asked, by [_clock], if nothing has come of it yet.
  Duration? _asked;

  late final _conversation = ConversationBuilder(scope: id);

  /// The kind of the block that is being written, of which only a part has
  /// come: text, thinking, or a tool call. Null when none is.
  EntryKind? _partialKind;

  /// What has come of that block: its text, or for a tool call the JSON of
  /// its input.
  final _partial = StringBuffer();

  /// How many blocks have been written before the one that is being
  /// written, which numbers the entry of each while only a part has come.
  int _partials = 0;

  /// The id of the entry of the text that is being written.
  String get _partialId => '$id/partial/$_partials';

  /// For each entry of a whole block of text, by its id, the id of the
  /// entry that showed the block while it was written.
  final _wrote = <String, String>{};

  /// The id of the entry that showed what had come of the text of the entry
  /// with the id [entry] while Claude wrote it, which that entry has taken
  /// the place of. Null for an entry that was not seen being written. A
  /// tool call has one id from when it is started.
  String? writtenAs(String entry) => _wrote[entry];

  /// The id and the tool of the call that is being written.
  String? _callId;
  Object? _callTool;

  /// Why the turn ended, when it did not end well.
  String? _failure;

  /// The exchanges of [transcript], which is of this turn's session, with
  /// this turn among them.
  ///
  /// Where the transcript holds the prompt, its exchange gets the replies
  /// that the transcript does not hold yet, and those that it does hold are
  /// the turn's own, which know of their subagents. A prompt that the
  /// transcript does not hold, or does not show, as with a slash command,
  /// is an exchange by itself.
  List<Exchange> among(List<Exchange> transcript) {
    final at = transcript.indexWhere((e) => e.prompt.id == prompt.id);
    if (at < 0) {
      final own = Exchange(session, prompt, replies: replies);
      // After the exchanges that were there when it was sent.
      final next = transcript.indexWhere((e) => e.time.isAfter(own.time));
      return [...transcript]..insert(next < 0 ? transcript.length : next, own);
    }
    final held = transcript[at];
    final own = {for (final reply in replies) reply.id: reply};
    final heldIds = {for (final reply in held.replies) reply.id};
    final merged = Exchange(
      // What the transcript says of the session is later than what was
      // known when the prompt was sent: a new session has its title now.
      held.session,
      held.prompt,
      replies: [
        for (final reply in held.replies) own[reply.id] ?? reply,
        for (final reply in replies)
          if (!heldIds.contains(reply.id)) reply,
      ],
    );
    return [...transcript]..[at] = merged;
  }

  /// Takes a message of the SDK. Returns whether it changed anything that
  /// this turn shows. Messages of kinds that are not known are left alone.
  bool add(Map<String, dynamic> message) {
    switch (message['type']) {
      case 'stream_event':
        // Any of these is Claude's answer coming.
        final waited = _asked != null;
        _asked = null;
        if (!_addStreamEvent(message['event']) && !waited) return false;
      case 'assistant':
        final had = _conversation.entries.length;
        _conversation.addAssistant(message);
        // The parts of a block are followed by the block as a whole, in a
        // message of its own, which takes their place. A subagent's messages
        // come whole only, while Claude may be writing.
        if (message['parent_tool_use_id'] == null) {
          final kind = _partialKind;
          final whole = _conversation.entries
              .skip(had)
              .where((e) => e.kind == kind && kind != EntryKind.tool)
              .firstOrNull;
          if (whole != null) _wrote[whole.id] = _partialId;
          final inner = message['message'];
          final model = inner is Map ? inner['model'] : null;
          // A message that Claude Code wrote itself, such as an error of
          // the API, has `<synthetic>` for its model.
          if (model is String && model.isNotEmpty && !model.startsWith('<')) {
            _model = model;
          }
          _endPartial();
        }
      case 'user':
        _conversation.addUser(message);
      case 'system':
        switch (message['subtype']) {
          case 'init':
            var changed = false;
            if (!_running) {
              // Claude Code says this before each time that Claude goes
              // to work, and here nothing was sent: it goes on by itself.
              _running = true;
              // What went wrong before is not how this turn ends now.
              _failure = null;
              suggestion = null;
              changed = true;
            }
            final model = message['model'];
            if (model is String && model.isNotEmpty && model != _model) {
              _model = model;
              changed = true;
            }
            if (message.containsKey('effort')) {
              final effort = message['effort'];
              final next = effort is String && effort.isNotEmpty
                  ? effort
                  : null;
              if (next != _effort) {
                _effort = next;
                changed = true;
              }
            }
            return changed;
          case 'status' when message['status'] == 'requesting':
            // Claude Code says so each time it asks Claude for more.
            _asked = _clock.elapsed;
          default:
            return false;
        }
        return true;
      case 'command_lifecycle':
        if (message['command_uuid'] != id) return false;
        final state = message['state'];
        final waited = _queued;
        if (state is String) _queued = state == 'queued';
        // A prompt that was dropped before Claude took it gets no result.
        if (state != 'cancelled' || !waited || !_running) return false;
        _stop();
      case 'result':
        _endPartial();
        // Claude was at work by itself when the prompt came, and this is
        // the end of that. The prompt is yet to be taken.
        if (_queued) {
          // What was told to stop is that work, and not the prompt.
          _interrupted = false;
          break;
        }
        final interrupted = _stop();
        // An error of the API ends a turn with success, and is the text of
        // Claude's last message. Being told to stop ends it as an error.
        if (message['subtype'] != 'success' && !interrupted) {
          final errors = message['errors'];
          final reasons = errors is List ? errors.whereType<String>() : null;
          _failure = reasons == null || reasons.isEmpty
              ? 'Claude stopped: ${message['subtype']}'
              : reasons.join('\n');
        }
      default:
        return false;
    }
    _stale = true;
    return true;
  }

  /// Ends the turn because the messages stopped coming: Claude was done,
  /// which a result has said already, or something broke.
  void end([String? failure]) {
    if (!_running) return;
    // One that was told to stop before Claude Code had the prompt.
    if (!_stop() || failure != null) {
      _failure = failure ?? 'Claude stopped without finishing its reply';
    }
    _stale = true;
  }

  /// Has Claude no longer at work. Returns whether it was told to stop.
  bool _stop() {
    _running = false;
    _asked = null;
    questions = null;
    _endPartial();
    final interrupted = _interrupted;
    _interrupted = false;
    return interrupted;
  }

  bool _addStreamEvent(Object? event) {
    if (event is! Map) return false;
    switch (event['type']) {
      case 'content_block_start':
        final block = event['content_block'];
        _endPartial();
        if (block is! Map) return false;
        switch (block['type']) {
          case 'text':
            _partialKind = EntryKind.assistant;
          case 'thinking':
            _partialKind = EntryKind.thinking;
          case 'tool_use':
            // A call is shown from when Claude starts to write it, as the
            // name of its tool alone at first.
            final id = block['id'];
            if (id is! String) return false;
            _partialKind = EntryKind.tool;
            _callId = id;
            _callTool = block['name'];
            return true;
        }
        return false;
      case 'content_block_delta':
        final delta = event['delta'];
        if (_partialKind == null || delta is! Map) return false;
        final text = switch (delta['type']) {
          'text_delta' => delta['text'],
          'thinking_delta' => delta['thinking'],
          'input_json_delta' => delta['partial_json'],
          _ => null,
        };
        if (text is! String || text.isEmpty) return false;
        _partial.write(text);
        return true;
    }
    // The end of a block is not acted on: the parts stay until the whole
    // block takes their place, whichever of the two comes first.
    return false;
  }

  void _endPartial() {
    if (_partialKind != null) _partials++;
    _partialKind = null;
    _partial.clear();
    _callId = _callTool = null;
  }

  void _update() {
    _stale = false;
    final kind = _partialKind;
    final partial = _partial.toString().trim();
    final failure = _failure;
    // These two are not in the transcript, so they have ids of their own.
    // The whole block that takes the place of its parts is another entry.
    _replies = [
      ..._conversation.entries,
      if (kind == EntryKind.tool)
        toolCall(
          id: _callId!,
          name: _callTool,
          input: _partialInput(partial),
          time: DateTime.now(),
          whole: false,
        )
      else if (kind != null && partial.isNotEmpty)
        Entry(kind, partial, id: _partialId, time: DateTime.now()),
      if (failure != null)
        Entry(
          EntryKind.problem,
          failure,
          id: '$id/problem',
          time: DateTime.now(),
        ),
    ];
  }
}

/// What can be told of the input of a tool call from the start of its JSON:
/// the whole input once it has all come, and until then those of its fields
/// that are text, the last of which may still be being written.
Map<String, Object?> _partialInput(String json) {
  try {
    final whole = jsonDecode(json);
    if (whole is Map<String, Object?>) return whole;
  } on FormatException {
    // Not all of it has come.
  }
  final fields = <String, Object?>{};
  String? key;
  var depth = 0;
  for (var i = 0; i < json.length; i++) {
    switch (json[i]) {
      case '{' || '[':
        depth++;
      case '}' || ']':
        depth--;
      case ',':
        if (depth == 1) key = null;
      case '"':
        // A string runs to the next quote that no backslash stands before.
        var end = i + 1;
        while (end < json.length && json[end] != '"') {
          end += json[end] == r'\' ? 2 : 1;
        }
        final text = _unescaped(json.substring(i + 1, min(end, json.length)));
        // Of the strings in the input itself, and not deeper, a key and its
        // value come by turns.
        if (depth == 1) {
          if (key == null) {
            key = text;
          } else {
            fields[key] = text;
            key = null;
          }
        }
        i = end;
    }
  }
  return fields;
}

/// The text that [escaped] stands for as the inside of a JSON string, which
/// may break off in the middle of an escape.
String _unescaped(String escaped) {
  for (var cut = 0; cut <= 6 && cut <= escaped.length; cut++) {
    try {
      final end = escaped.length - cut;
      return jsonDecode('"${escaped.substring(0, end)}"') as String;
    } on FormatException {
      // Try without the last character.
    }
  }
  return escaped;
}

final _random = Random.secure();

/// A random (version 4) UUID.
String randomUuid() {
  final bytes = [for (var i = 0; i < 16; i++) _random.nextInt(256)];
  bytes[6] = bytes[6] & 0x0f | 0x40;
  bytes[8] = bytes[8] & 0x3f | 0x80;
  final hex = [
    for (final byte in bytes) byte.toRadixString(16).padLeft(2, '0'),
  ];
  return [
    hex.sublist(0, 4),
    hex.sublist(4, 6),
    hex.sublist(6, 8),
    hex.sublist(8, 10),
    hex.sublist(10),
  ].map((part) => part.join()).join('-');
}
