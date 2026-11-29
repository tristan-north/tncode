import 'dart:math';

import 'conversation.dart';
import 'sessions.dart';

/// A prompt sent to Claude from the app and what has come back for it so
/// far, made from the messages of the Agent SDK.
///
/// The transcript of the session gets the same messages, with the same ids,
/// a little later. So the entries made here are the entries that a read of
/// the transcript makes, known sooner, and [among] puts the two together.
/// What only the turn has is the text that is still being written, and what
/// a subagent does.
class LiveTurn {
  LiveTurn(this.session, String text) : id = _uuid() {
    prompt = Entry(EntryKind.user, text, id: '$id/0', time: DateTime.now());
  }

  /// The id that the prompt's message is given, in the transcript too.
  final String id;
  final SessionInfo session;

  /// The prompt, which has the id of the entry that the transcript will
  /// hold for it.
  late final Entry prompt;

  /// What has come back, the oldest first.
  List<Entry> get replies => _replies;
  List<Entry> _replies = const [];

  /// False once Claude has finished, or cannot go on.
  bool get running => _running;
  bool _running = true;

  /// How long ago the prompt was sent.
  Duration get age => _clock.elapsed;
  final _clock = Stopwatch()..start();

  /// How long it took for Claude Code to start and take the prompt: from
  /// when the prompt was sent until Claude Code said that it was at work on
  /// it. A new Claude Code is started for every prompt, and in this time
  /// it reads the session and its settings, runs the hooks of a session's
  /// start and connects to its MCP servers, which the sidecar waits for.
  /// Null until it has started.
  Duration? get startup => _startup;
  Duration? _startup;

  late final _conversation = ConversationBuilder(scope: id);

  /// The text or thinking that is being written, of which only a part has
  /// come.
  EntryKind? _partialKind;
  final _partial = StringBuffer();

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
      final own = Exchange(session, prompt, replies: _replies);
      // After the exchanges that were there when it was sent.
      final next = transcript.indexWhere((e) => e.time.isAfter(own.time));
      return [...transcript]..insert(next < 0 ? transcript.length : next, own);
    }
    final held = transcript[at];
    final own = {for (final reply in _replies) reply.id: reply};
    final heldIds = {for (final reply in held.replies) reply.id};
    final merged = Exchange(
      session,
      held.prompt,
      replies: [
        for (final reply in held.replies) own[reply.id] ?? reply,
        for (final reply in _replies)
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
        if (!_addStreamEvent(message['event'])) return false;
      case 'assistant':
        _conversation.addAssistant(message);
        // The parts of a block are followed by the block as a whole, in a
        // message of its own, which takes their place. A subagent's messages
        // come whole only, while Claude may be writing.
        if (message['parent_tool_use_id'] == null) _endPartial();
      case 'user':
        _conversation.addUser(message);
      case 'system':
        // The first thing that Claude Code says of a prompt.
        if (message['subtype'] != 'init' || _startup != null) return false;
        _startup = _clock.elapsed;
        return true;
      case 'result':
        _running = false;
        _endPartial();
        // An error of the API ends a turn with success, and is the text of
        // Claude's last message.
        if (message['subtype'] != 'success') {
          final errors = message['errors'];
          final reasons = errors is List ? errors.whereType<String>() : null;
          _failure = reasons == null || reasons.isEmpty
              ? 'Claude stopped: ${message['subtype']}'
              : reasons.join('\n');
        }
      default:
        return false;
    }
    _update();
    return true;
  }

  /// Ends the turn because the messages stopped coming: Claude was done,
  /// which a result has said already, or something broke.
  void end([String? failure]) {
    if (!_running) return;
    _running = false;
    _failure = failure ?? 'Claude stopped without finishing its reply';
    _endPartial();
    _update();
  }

  bool _addStreamEvent(Object? event) {
    if (event is! Map) return false;
    switch (event['type']) {
      case 'content_block_start':
        final block = event['content_block'];
        _endPartial();
        _partialKind = switch (block is Map ? block['type'] : null) {
          'text' => EntryKind.assistant,
          'thinking' => EntryKind.thinking,
          _ => null,
        };
        return false;
      case 'content_block_delta':
        final delta = event['delta'];
        if (_partialKind == null || delta is! Map) return false;
        final text = switch (delta['type']) {
          'text_delta' => delta['text'],
          'thinking_delta' => delta['thinking'],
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
    _partialKind = null;
    _partial.clear();
  }

  void _update() {
    final kind = _partialKind;
    final partial = _partial.toString().trim();
    final failure = _failure;
    // These two are not in the transcript, so they have ids of their own.
    // The whole block that takes the place of its parts is another entry.
    _replies = [
      ..._conversation.entries,
      if (kind != null && partial.isNotEmpty)
        Entry(kind, partial, id: '$id/partial', time: DateTime.now()),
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

final _random = Random.secure();

/// A random (version 4) UUID.
String _uuid() {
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
