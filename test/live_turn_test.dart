import 'package:flutter_test/flutter_test.dart';
import 'package:tncode/conversation.dart';
import 'package:tncode/live_turn.dart';
import 'package:tncode/sessions.dart';

final _session = SessionInfo(
  id: 'abc',
  path: '/sessions/abc.jsonl',
  title: 'A session',
  projectDir: '/home/me/dev/app',
  lastActivity: DateTime(2026),
);

Map<String, dynamic> _event(Map<String, dynamic> event) => {
  'type': 'stream_event',
  'event': event,
  'parent_tool_use_id': null,
};

Map<String, dynamic> _start(String type) => _event({
  'type': 'content_block_start',
  'index': 0,
  'content_block': {'type': type},
});

Map<String, dynamic> _delta(String text) => _event({
  'type': 'content_block_delta',
  'index': 0,
  'delta': {'type': 'text_delta', 'text': text},
});

final _stop = _event({'type': 'content_block_stop', 'index': 0});

Map<String, dynamic> _assistant(
  List<Map<String, dynamic>> content, {
  String? parent,
  String? uuid,
}) => {
  'type': 'assistant',
  'uuid': ?uuid,
  'parent_tool_use_id': parent,
  'message': {'id': 'msg_1', 'role': 'assistant', 'content': content},
};

Map<String, dynamic> _text(String text) => {'type': 'text', 'text': text};

Map<String, dynamic> _tool(String id, String name, String command) => {
  'type': 'tool_use',
  'id': id,
  'name': name,
  'input': {'command': command},
};

Map<String, dynamic> _result(String id, String output, {String? parent}) => {
  'type': 'user',
  'parent_tool_use_id': parent,
  'message': {
    'role': 'user',
    'content': [
      {'type': 'tool_result', 'tool_use_id': id, 'content': output},
    ],
  },
};

void main() {
  late LiveTurn turn;

  setUp(() => turn = LiveTurn(_session, 'Hello'));

  List<(EntryKind, String)> replies() => [
    for (final entry in turn.replies) (entry.kind, entry.text),
  ];

  test('starts as the prompt alone, with an id of its own', () {
    expect(turn.prompt.text, 'Hello');
    expect(
      turn.id,
      matches(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ),
      ),
    );
    expect(turn.prompt.id, '${turn.id}/0');
    expect(LiveTurn(_session, 'Hello').id, isNot(turn.id));
    expect(turn.running, isTrue);
    expect(replies(), isEmpty);
  });

  test('tells how long Claude Code took to start', () async {
    expect(turn.startup, isNull);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(turn.add({'type': 'system', 'subtype': 'hook_started'}), isFalse);
    expect(turn.startup, isNull);

    expect(turn.add({'type': 'system', 'subtype': 'init'}), isTrue);
    final startup = turn.startup!;
    expect(startup, greaterThanOrEqualTo(const Duration(milliseconds: 20)));
    expect(turn.age, greaterThanOrEqualTo(startup));
    // It is the time of the first start, whatever comes later.
    expect(turn.add({'type': 'system', 'subtype': 'init'}), isFalse);
    expect(turn.startup, startup);
  });

  test('the whole block takes the place of its parts', () {
    expect(turn.add(_start('text')), isFalse);
    expect(turn.add(_delta('Run')), isTrue);
    expect(turn.add(_delta('ning it')), isTrue);
    expect(replies(), [(EntryKind.assistant, 'Running it')]);

    // The SDK sends the block whole before it says that the block has ended.
    expect(turn.add(_assistant([_text('Running it now.')])), isTrue);
    expect(replies(), [(EntryKind.assistant, 'Running it now.')]);
    expect(turn.add(_stop), isFalse);
    expect(replies(), [(EntryKind.assistant, 'Running it now.')]);
  });

  test('parts stay when their block ends before it comes whole', () {
    turn
      ..add(_start('text'))
      ..add(_delta('Half'))
      ..add(_stop);
    expect(replies(), [(EntryKind.assistant, 'Half')]);
    turn.add(_assistant([_text('Half and half.')]));
    expect(replies(), [(EntryKind.assistant, 'Half and half.')]);
  });

  test('each block of one message is written after the one before', () {
    turn
      ..add(_start('thinking'))
      ..add(
        _event({
          'type': 'content_block_delta',
          'delta': {'type': 'thinking_delta', 'thinking': 'Hmm'},
        }),
      );
    expect(replies(), [(EntryKind.thinking, 'Hmm')]);
    turn
      ..add(
        _assistant([
          {'type': 'thinking', 'thinking': 'Hmm.'},
        ]),
      )
      ..add(_stop)
      ..add(_start('text'))
      ..add(_delta('So'));
    expect(replies(), [
      (EntryKind.thinking, 'Hmm.'),
      (EntryKind.assistant, 'So'),
    ]);
  });

  test('the parts of a tool call are not shown', () {
    turn.add(_start('tool_use'));
    expect(
      turn.add(
        _event({
          'type': 'content_block_delta',
          'delta': {'type': 'input_json_delta', 'partial_json': '{"comm'},
        }),
      ),
      isFalse,
    );
    expect(replies(), isEmpty);
  });

  test('a result goes to its tool call', () {
    turn
      ..add(_assistant([_tool('t1', 'Bash', 'echo hi')]))
      ..add(_result('t1', 'hi'));
    final call = turn.replies.single;
    expect(call.kind, EntryKind.tool);
    expect(call.toolName, 'Bash');
    expect(call.toolResult, 'hi');
  });

  test('a call that was not allowed says so, as the SDK tells it', () {
    turn
      ..add(_assistant([_tool('t1', 'Bash', 'echo hi')]))
      ..add(_assistant([_tool('t2', 'Bash', 'echo ho')]))
      ..add({
        ..._result('t1', 'Not now'),
        'tool_result_meta': [
          {
            'id': 't1',
            'permission_decision': {'decision': 'reject'},
          },
          {
            'id': 't2',
            'permission_decision': {'decision': 'accept'},
          },
        ],
      })
      ..add(_result('t2', 'ho'));
    expect([for (final call in turn.replies) call.toolDenied], [true, false]);
    expect(turn.replies.first.toolResult, 'Not now');
  });

  test('a call that was not allowed says so, as a transcript tells it', () {
    final conversation = ConversationBuilder()
      ..addAssistant(_assistant([_tool('t1', 'Bash', 'echo hi')]))
      ..addUser({
        ..._result('t1', 'Not now'),
        'toolDenialKind': 'permission-rule',
        'permissionDecision': {'decision': 'reject', 'source': 'user_reject'},
      });
    expect(conversation.entries.single.toolDenied, isTrue);
  });

  test('what a subagent does goes under the call that started it', () {
    turn
      ..add(_assistant([_tool('agent', 'Agent', 'look around')]))
      ..add({
        'type': 'user',
        'parent_tool_use_id': 'agent',
        'message': {
          'role': 'user',
          'content': [_text('Look around.')],
        },
      })
      ..add(_start('text'))
      ..add(_delta('Wait'))
      ..add(_assistant([_tool('t2', 'Bash', 'ls')], parent: 'agent'))
      ..add(_result('t2', 'a.txt', parent: 'agent'))
      ..add(_assistant([_text('One file.')], parent: 'agent'));

    // The subagent's messages leave what Claude is writing where it is.
    expect(replies(), [
      (EntryKind.tool, 'look around'),
      (EntryKind.assistant, 'Wait'),
    ]);
    final children = turn.replies.first.children;
    expect(
      [for (final child in children) (child.kind, child.text)],
      [(EntryKind.tool, 'ls'), (EntryKind.assistant, 'One file.')],
    );
    expect(children.first.toolResult, 'a.txt');
  });

  test('a result ends the turn', () {
    turn.add(_assistant([_text('Done.')]));
    expect(turn.add({'type': 'result', 'subtype': 'success'}), isTrue);
    expect(turn.running, isFalse);
    expect(replies(), [(EntryKind.assistant, 'Done.')]);
    // Nothing more is made of the end of the messages.
    turn.end();
    expect(replies(), [(EntryKind.assistant, 'Done.')]);
  });

  test('a result that is an error says why', () {
    turn.add({
      'type': 'result',
      'subtype': 'error_during_execution',
      'errors': ['It broke', 'badly'],
    });
    expect(turn.running, isFalse);
    expect(replies(), [(EntryKind.problem, 'It broke\nbadly')]);
  });

  test('messages that stop before a result end the turn badly', () {
    turn
      ..add(_start('text'))
      ..add(_delta('Half'))
      ..end('The sidecar stopped');
    expect(turn.running, isFalse);
    expect(replies(), [(EntryKind.problem, 'The sidecar stopped')]);
  });

  test('messages that are not known are left alone', () {
    expect(turn.add({'type': 'rate_limit_event'}), isFalse);
    expect(turn.add({'type': 'system', 'subtype': 'status'}), isFalse);
    expect(turn.add({'type': 'stream_event'}), isFalse);
    expect(turn.add({'type': 'stream_event', 'event': 7}), isFalse);
    expect(turn.add({'type': 'assistant', 'message': 'odd'}), isTrue);
    expect(turn.add({}), isFalse);
    expect(replies(), isEmpty);
    expect(turn.running, isTrue);
  });

  group('among the exchanges of the transcript', () {
    /// What reading the transcript makes of the same messages.
    Exchange read(String promptId, List<Map<String, dynamic>> messages) {
      final conversation = ConversationBuilder();
      messages.forEach(conversation.addAssistant);
      return Exchange(
        _session,
        Entry(EntryKind.user, 'Hello', id: promptId, time: DateTime(2026)),
        replies: conversation.entries,
      );
    }

    final earlier = Exchange(
      _session,
      Entry(EntryKind.user, 'Earlier', id: 'e/0', time: DateTime(2025)),
    );

    List<List<String>> texts(List<Exchange> exchanges) => [
      for (final exchange in exchanges)
        [exchange.prompt.text, for (final e in exchange.replies) e.text],
    ];

    test('is an exchange by itself until the transcript holds its prompt', () {
      turn.add(_assistant([_text('Hi')], uuid: 'a'));
      expect(texts(turn.among([earlier])), [
        ['Earlier'],
        ['Hello', 'Hi'],
      ]);
      expect(texts(turn.among([])), [
        ['Hello', 'Hi'],
      ]);
    });

    test('gives the exchange of its prompt what the transcript lacks', () {
      final first = _assistant([_text('First')], uuid: 'a');
      final call = _assistant([_tool('t1', 'Agent', 'look')], uuid: 'b');
      turn
        ..add(first)
        ..add(call)
        ..add(_assistant([_text('In the subagent')], parent: 't1', uuid: 'c'))
        ..add(_assistant([_text('Last')], uuid: 'd'))
        ..add(_start('text'))
        ..add(_delta('Being writ'));

      // The transcript is behind: it has the prompt and two replies.
      final held = read(turn.prompt.id, [first, call]);
      final merged = turn.among([earlier, held]);
      expect(texts(merged), [
        ['Earlier'],
        ['Hello', 'First', 'look', 'Last', 'Being writ'],
      ]);
      // Each entry is there once, under the name it has in the transcript.
      final replies = merged.last.replies;
      expect([for (final e in replies) e.id].sublist(0, 3), [
        'a/0',
        'b/0',
        'd/0',
      ]);
      expect(merged.last.prompt, same(held.prompt));
      // The call is the turn's own, which knows what its subagent did.
      expect(replies[1].children.single.text, 'In the subagent');
    });

    test('adds nothing to a transcript that holds it all', () {
      final only = _assistant([_text('Hi')], uuid: 'a');
      turn
        ..add(only)
        ..add({'type': 'result', 'subtype': 'success'});
      final later = Exchange(
        _session,
        Entry(EntryKind.user, 'Later', id: 'l/0', time: DateTime(2100)),
      );
      expect(
        texts(
          turn.among([
            read(turn.prompt.id, [only]),
            later,
          ]),
        ),
        [
          ['Hello', 'Hi'],
          ['Later'],
        ],
      );
    });

    test('a prompt that the transcript does not show comes before what '
        'was said after it', () {
      turn.add(_assistant([_text('Context usage')], uuid: 'a'));
      final later = Exchange(
        _session,
        Entry(EntryKind.user, 'Later', id: 'l/0', time: DateTime(2100)),
      );
      expect(texts(turn.among([earlier, later])), [
        ['Earlier'],
        ['Hello', 'Context usage'],
        ['Later'],
      ]);
    });
  });
}
