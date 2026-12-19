import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tncode/agent.dart';
import 'package:tncode/session_controller.dart';
import 'package:tncode/sidecar.dart';

var _second = 0;

String _stamp() => DateTime.utc(
  2026,
  1,
  1,
).add(Duration(seconds: _second++)).toIso8601String();

String _user(String text, {String cwd = '/home/me/dev/app'}) => jsonEncode({
  'type': 'user',
  'timestamp': _stamp(),
  'cwd': cwd,
  'message': {'role': 'user', 'content': text},
});

String _assistant(List<Map<String, Object?>> content) => jsonEncode({
  'type': 'assistant',
  'timestamp': _stamp(),
  'message': {'role': 'assistant', 'content': content},
});

Map<String, Object?> _text(String text) => {'type': 'text', 'text': text};

Map<String, Object?> _tool(String command) => {
  'type': 'tool_use',
  'id': command,
  'name': 'Bash',
  'input': {'command': command},
};

/// A prompt, a tool call and a reply.
List<String> _exchange(String prompt, {String cwd = '/home/me/dev/app'}) => [
  _user(prompt, cwd: cwd),
  _assistant([_tool('ls $prompt')]),
  _assistant([_text('Reply to $prompt')]),
];

/// Stands in for the sidecar.
class _FakeSidecar implements Sidecar {
  _FakeSidecar(this.say);

  final void Function(Map<String, dynamic>) say;

  /// The prompts that were sent.
  final sent = <Map<String, Object?>>[];

  /// What else was asked of the sidecar.
  final asked = <Map<String, Object?>>[];

  @override
  void send(Map<String, Object?> message) =>
      (message['type'] == 'send' ? sent : asked).add(message);

  @override
  void kill() {}

  /// The id of the prompt that was sent.
  String get prompt => sent.single['prompt'] as String;

  /// Says a message of the SDK for the session that the prompt was sent to.
  void message(Map<String, Object?> message) => say({
    'type': 'message',
    'session': sent.single['session'],
    'code': sent.single['code'],
    'message': message,
  });
}

void main() {
  late Directory root;
  late SessionController controller;
  final loads = <Loaded>[];
  final problems = <String>[];
  Completer<void>? loaded;

  setUp(() {
    root = Directory.systemTemp.createTempSync('tncode_controller');
    loads.clear();
    problems.clear();
  });
  tearDown(() {
    controller.dispose();
    root.deleteSync(recursive: true);
  });

  File write(String id, List<String> lines, {bool append = false}) {
    final file = File('${root.path}/-proj/$id.jsonl');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      '${lines.join('\n')}\n',
      mode: append ? FileMode.append : FileMode.write,
    );
    return file;
  }

  /// Waits for the next load that changes the exchanges.
  Future<void> nextLoad() {
    final waiting = loaded = Completer<void>();
    return waiting.future.timeout(const Duration(seconds: 5));
  }

  Future<void> start({
    String? onlySession,
    String? startProject,
    Agent? agent,
  }) {
    controller = SessionController(
      root: root.path,
      onlySession: onlySession,
      startProject: startProject,
      agent: agent,
      onLoaded: (kind) {
        loads.add(kind);
        loaded?.complete();
        loaded = null;
      },
      onProblem: problems.add,
    );
    return nextLoad();
  }

  List<String> texts() => [
    for (final row in controller.rows)
      if (row is EntryRow) row.entry.text,
  ];

  test('opens the session with the latest message', () async {
    write('old', _exchange('one'));
    write('new', _exchange('two', cwd: '/home/me/dev/other'));
    await start();

    expect(loads, [Loaded.first]);
    expect([for (final s in controller.sessions) s.id], ['new', 'old']);
    expect(controller.session, endsWith('new.jsonl'));
    expect(controller.project, '/home/me/dev/other');
    expect(controller.projects, ['/home/me/dev/other', '/home/me/dev/app']);
    expect(controller.rows.first, isA<HeadingRow>());
    expect(texts(), ['two', 'ls two', 'Reply to two']);
    expect(problems, isEmpty);
  });

  test('offers only the session that is named', () async {
    write('abc', _exchange('one'));
    write('xyz', _exchange('two'));
    await start(onlySession: 'ab');
    expect([for (final s in controller.sessions) s.id], ['abc']);
    expect(texts(), ['one', 'ls one', 'Reply to one']);
  });

  test('says so when no session or project is the one named', () async {
    write('abc', _exchange('one'));
    await start(onlySession: 'nothing');
    expect(problems, ['no session matches "nothing"']);
    expect(controller.exchanges, isEmpty);

    controller.dispose();
    problems.clear();
    await start(startProject: 'nothing');
    expect(problems, ['no project matches "nothing"']);
    expect(texts(), ['one', 'ls one', 'Reply to one']);
  });

  test('opens at the latest session of the project that is named', () async {
    write('a', _exchange('one'));
    write('b', _exchange('two'));
    write('c', _exchange('three', cwd: '/home/me/dev/other'));
    await start(startProject: 'app');
    expect(controller.session, endsWith('b.jsonl'));
    expect(texts(), ['two', 'ls two', 'Reply to two']);
  });

  test('shows another session or project when it is picked', () async {
    write('a', _exchange('one'));
    write('b', _exchange('two'));
    write('c', _exchange('three', cwd: '/home/me/dev/other'));
    await start();
    expect(texts().first, 'three');

    controller.selectSession(controller.sessions[2]);
    expect(controller.session, endsWith('a.jsonl'));
    await nextLoad();
    expect(texts().first, 'one');

    controller.selectProject('/home/me/dev/other');
    await nextLoad();
    expect(texts().first, 'three');
    expect(loads, [Loaded.first, Loaded.switched, Loaded.switched]);
  });

  test('shows tool calls, and only what is searched for', () async {
    write('a', [..._exchange('one'), ..._exchange('two')]);
    await start();
    var notified = 0;
    controller.addListener(() => notified++);

    expect(texts(), [
      'one',
      'ls one',
      'Reply to one',
      'two',
      'ls two',
      'Reply to two',
    ]);
    expect(controller.entryCount, 6);

    controller.query = '  LS ';
    expect(controller.query, 'ls');
    expect(texts(), ['ls one', 'ls two']);
    expect(controller.rows.whereType<HeadingRow>(), hasLength(2));

    controller.query = 'reply to two';
    expect(texts(), ['Reply to two']);
    expect(controller.rows.whereType<HeadingRow>(), hasLength(1));

    controller.query = 'nowhere';
    expect(controller.rows, isEmpty);
    expect(notified, 3);
  });

  test('follows the session, and keeps what was opened open', () async {
    final file = write('a', _exchange('one'));
    write('b', _exchange('other'));
    // The session on the page is the one written to last.
    file.writeAsStringSync('${_user('two')}\n', mode: FileMode.append);
    await start();
    expect(texts(), ['one', 'ls one', 'Reply to one', 'two']);

    final tool = controller.rows.whereType<EntryRow>().elementAt(1).entry;
    expect(controller.isOpen(tool), isFalse);
    controller.toggle(tool);
    expect(controller.isOpen(tool), isTrue);

    write('a', [
      _assistant([_text('Reply to two')]),
    ], append: true);
    await nextLoad();
    expect(loads, [Loaded.first, Loaded.updated]);
    expect(texts(), ['one', 'ls one', 'Reply to one', 'two', 'Reply to two']);
    // The entries are new ones, and the tool call is still open.
    final again = controller.rows.whereType<EntryRow>().elementAt(1).entry;
    expect(again, isNot(same(tool)));
    expect(controller.nameOf(again), (file.path, 'ls one'));
    expect(controller.isOpen(again), isTrue);
  });

  test('a change to another session leaves the page as it is', () async {
    write('b', _exchange('other'));
    write('a', _exchange('one'));
    await start();
    final rows = controller.rows;
    final titles = Completer<void>();
    controller.addListener(() {
      if (!titles.isCompleted) titles.complete();
    });

    write('b', [
      jsonEncode({'type': 'ai-title', 'aiTitle': 'B'}),
    ], append: true);
    await titles.future.timeout(const Duration(seconds: 5));
    expect(controller.sessions.last.title, 'B');
    expect(controller.rows, same(rows));
    expect(loads, [Loaded.first]);
  });

  /// A line of a transcript, or a message of the SDK, with an id.
  Map<String, Object?> message(String type, String uuid, Object content) => {
    'type': type,
    'uuid': uuid,
    'timestamp': _stamp(),
    'cwd': root.path,
    'message': {'role': type, 'content': content},
  };

  test('shows a prompt sent to Claude and its replies as they come, each '
      'once when the transcript holds it too', () async {
    _FakeSidecar? sidecar;
    final agent = Agent(
      start: ({required onMessage, required onExit}) async =>
          sidecar = _FakeSidecar(onMessage),
    );
    addTearDown(agent.dispose);
    // The directory of the session has to be there to send from.
    write('a', _exchange('one', cwd: root.path));
    await start(agent: agent);
    expect(controller.canSend, isTrue);

    controller.send('two');
    expect(texts(), ['one', 'ls one', 'Reply to one', 'two']);
    expect(controller.exchanges, hasLength(2));
    expect(controller.canSend, isFalse);
    await pumpEventQueue();
    expect(sidecar!.sent.single['session'], 'a');
    expect(sidecar!.sent.single['cwd'], root.path);

    final call = message('assistant', 'call', [_tool('ls two')]);
    final reply = message('assistant', 'reply', [_text('Reply to two')]);
    sidecar!.message(call);
    expect(texts(), ['one', 'ls one', 'Reply to one', 'two', 'ls two']);
    final tool = controller.rows.whereType<EntryRow>().last.entry;
    controller.toggle(tool);
    final name = controller.nameOf(tool);
    expect(name, (controller.session, 'ls two'));

    // The transcript gets the prompt and the call while Claude is at work.
    write('a', [
      jsonEncode(message('user', sidecar!.prompt, 'two')),
      jsonEncode(call),
    ], append: true);
    await nextLoad();
    expect(texts(), ['one', 'ls one', 'Reply to one', 'two', 'ls two']);
    expect(controller.exchanges, hasLength(2));

    sidecar!.message(reply);
    sidecar!.message({'type': 'result', 'subtype': 'success'});
    expect(controller.canSend, isTrue);
    final all = [
      'one',
      'ls one',
      'Reply to one',
      'two',
      'ls two',
      'Reply to two',
    ];
    expect(texts(), all);

    // Nothing changes when the transcript holds the rest, and the call
    // that was opened while it came is still open.
    write('a', [jsonEncode(reply)], append: true);
    await nextLoad();
    expect(texts(), all);
    final again = controller.rows.whereType<EntryRow>().elementAt(4).entry;
    expect(controller.nameOf(again), name);
    expect(controller.isOpen(again), isTrue);
  });

  test('a rewind leaves out what follows, and the next prompt goes on from '
      'there', () async {
    _FakeSidecar? sidecar;
    final agent = Agent(
      start: ({required onMessage, required onExit}) async =>
          sidecar = _FakeSidecar(onMessage),
    );
    addTearDown(agent.dispose);
    String line(String type, String id, String? parent, Object content) =>
        jsonEncode({
          'type': type,
          'uuid': id,
          'parentUuid': parent,
          'timestamp': _stamp(),
          'cwd': root.path,
          'message': {'role': type, 'content': content},
        });
    final file = write('a', [
      line('user', 'u1', null, 'one'),
      line('assistant', 'a1', 'u1', [_text('Reply to one')]),
      line('user', 'u2', 'a1', 'two'),
      line('assistant', 'a2', 'u2', [_text('Reply to two')]),
    ]);
    await start(agent: agent);
    expect(texts(), ['one', 'Reply to one', 'two', 'Reply to two']);

    final points = await controller.rewindPoints();
    expect([for (final p in points) p.text], ['one', 'two']);
    expect(controller.rewind(points.first), isNotNull);
    expect(controller.rewind(points.last), isNull);
    await nextLoad();
    expect(loads.last, Loaded.switched);
    expect(texts(), ['one', 'Reply to one']);
    expect([for (final p in await controller.rewindPoints()) p.text], ['one']);

    controller.send('three');
    await pumpEventQueue();
    expect(sidecar!.sent.single['resumeAt'], 'a1');
    expect(texts(), ['one', 'Reply to one', 'three']);

    // Claude Code writes the prompt after the line it was rewound to.
    file.writeAsStringSync(
      '${line('user', sidecar!.prompt, 'a1', 'three')}\n',
      mode: FileMode.append,
    );
    await nextLoad();
    expect(texts(), ['one', 'Reply to one', 'three']);
    sidecar!.message({'type': 'result', 'subtype': 'success'});
    final three = sidecar!.prompt;
    sidecar!.sent.clear();
    controller.send('four');
    await pumpEventQueue();
    expect(sidecar!.sent.single.containsKey('resumeAt'), isFalse);
    expect(controller.notice, isNull);
    sidecar!.message({'type': 'result', 'subtype': 'success'});

    // A rewind is dropped, and said to be, when the conversation goes on
    // from its end, as when Claude Code is used there meanwhile.
    final again = await controller.rewindPoints();
    expect([for (final p in again) p.text], ['one', 'three']);
    expect(controller.rewind(again[1]), isNull);
    await nextLoad();
    expect(texts(), ['one', 'Reply to one']);
    file.writeAsStringSync(
      '${line('user', 'u9', three, 'elsewhere')}\n',
      mode: FileMode.append,
    );
    await nextLoad();
    expect(texts(), ['one', 'Reply to one', 'three', 'elsewhere']);
    expect(controller.notice, contains('rewind was dropped'));
    sidecar!.sent.clear();
    controller.send('five');
    await pumpEventQueue();
    expect(sidecar!.sent.single.containsKey('resumeAt'), isFalse);
    expect(controller.notice, isNull);
  });

  test('a row keeps its key from when Claude starts to write it, and the '
      'row of the indicator comes under the turn', () async {
    _FakeSidecar? sidecar;
    final agent = Agent(
      start: ({required onMessage, required onExit}) async =>
          sidecar = _FakeSidecar(onMessage),
    );
    addTearDown(agent.dispose);
    write('a', _exchange('one', cwd: root.path));
    await start(agent: agent);
    expect(controller.rows.whereType<WorkingRow>(), isEmpty);
    List<String> keys() => [for (final row in controller.rows) row.key];
    Map<String, Object?> part(Map<String, Object?> event) => {
      'type': 'stream_event',
      'parent_tool_use_id': null,
      'event': event,
    };
    void write_(String kind, String text) {
      sidecar!.message(
        part({
          'type': 'content_block_start',
          'content_block': {'type': kind},
        }),
      );
      sidecar!.message(
        part({
          'type': 'content_block_delta',
          'delta': kind == 'thinking'
              ? {'type': 'thinking_delta', 'thinking': text}
              : {'type': 'text_delta', 'text': text},
        }),
      );
    }

    controller.send('two');
    await pumpEventQueue();
    expect(controller.rows.last, isA<WorkingRow>());
    expect(controller.rows[controller.rows.length - 2], isA<EntryRow>());
    final before = keys();

    // The rows of what is being written come above the indicator.
    write_('thinking', 'Hmm');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(texts().last, 'Hmm');
    final thinking = keys()[before.length - 1];
    expect(keys(), [...before]..insert(before.length - 1, thinking));

    // The whole block has the key of what was written of it.
    final thought = message('assistant', 'think', [
      {'type': 'thinking', 'thinking': 'Hmm, yes'},
    ]);
    sidecar!.message(thought);
    expect(texts().last, 'Hmm, yes');
    final written = keys();
    expect(written[before.length - 1], thinking);

    // The next block is another row, with another key.
    write_('text', 'Reply');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(texts().last, 'Reply');
    final text = keys()[before.length];
    expect(keys().toSet(), hasLength(keys().length));
    final reply = message('assistant', 'reply', [_text('Reply to two')]);
    sidecar!.message(reply);
    sidecar!.message({'type': 'result', 'subtype': 'success'});
    expect(texts().last, 'Reply to two');
    expect(keys(), [...written]..insert(before.length, text));
    expect(controller.rows.last, isA<WorkingRow>());
    final done = keys();

    // The keys stay when the transcript holds the turn, and when the turn
    // is no longer the last one.
    write('a', [
      jsonEncode(message('user', sidecar!.prompt, 'two')),
      jsonEncode(thought),
      jsonEncode(reply),
    ], append: true);
    await nextLoad();
    expect(keys(), done);
    sidecar!.sent.clear();
    controller.send('three');
    await pumpEventQueue();
    expect(keys().take(done.length - 1), done.take(done.length - 1));
    expect(controller.rows.whereType<WorkingRow>(), hasLength(1));
    expect(controller.rows.last, isA<WorkingRow>());

    // A search leaves the indicator with the rows of its exchange that match.
    controller.query = 'three';
    expect(texts(), ['three']);
    expect(controller.rows.last, isA<WorkingRow>());
    controller.query = 'one';
    expect(controller.rows.whereType<WorkingRow>(), isEmpty);
  });

  test('shows a turn in its own session alone', () async {
    _FakeSidecar? sidecar;
    final agent = Agent(
      start: ({required onMessage, required onExit}) async =>
          sidecar = _FakeSidecar(onMessage),
    );
    addTearDown(agent.dispose);
    write('a', _exchange('one', cwd: root.path));
    write('b', _exchange('other', cwd: root.path));
    await start(agent: agent);
    final other = controller.sessions.first;
    final sentTo = controller.sessions.last;
    controller.selectSession(sentTo);
    await nextLoad();

    // A slash command, which the transcript does not show.
    controller.send('/context');
    await pumpEventQueue();
    sidecar!.message(message('assistant', 'usage', [_text('Context usage')]));
    sidecar!.message({'type': 'result', 'subtype': 'success'});
    expect(texts().sublist(3), ['/context', 'Context usage']);

    controller.selectSession(other);
    await nextLoad();
    expect(texts(), ['other', 'ls other', 'Reply to other']);
    controller.selectSession(sentTo);
    await nextLoad();
    expect(texts().sublist(3), ['/context', 'Context usage']);
  });

  test('a new session is started by its first prompt, with an id made here, '
      'and goes on as any other when its transcript is read', () async {
    _FakeSidecar? sidecar;
    final agent = Agent(
      start: ({required onMessage, required onExit}) async =>
          sidecar = _FakeSidecar(onMessage),
    );
    addTearDown(agent.dispose);
    final other = write('a', _exchange('one', cwd: root.path));
    await start(agent: agent);

    controller.newSession();
    await nextLoad();
    expect(loads.last, Loaded.switched);
    expect(controller.isNew, isTrue);
    expect(controller.exchanges, isEmpty);
    expect(controller.project, root.path);
    expect(controller.sessions.map((s) => s.title), ['New session', 'one']);
    final path = controller.session!;
    expect(path, isNot(other.path));
    expect(File(path).parent.path, other.parent.path);
    // Asking again leaves the one that is open.
    controller.newSession();
    expect(controller.session, path);
    expect(controller.canSend, isTrue);

    controller.send('two');
    expect(texts(), ['two']);
    expect(controller.isNew, isFalse);
    await pumpEventQueue();
    final id = sidecar!.sent.single['session'] as String;
    expect(path, '${other.parent.path}/$id.jsonl');
    expect(id, matches(RegExp(r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$')));
    expect(sidecar!.sent.single['fresh'], isTrue);
    expect(sidecar!.sent.single['cwd'], root.path);

    final reply = message('assistant', 'reply', [_text('Reply to two')]);
    sidecar!.message(reply);
    sidecar!.message({'type': 'result', 'subtype': 'success'});
    expect(texts(), ['two', 'Reply to two']);

    // Claude Code writes the transcript where it was expected.
    File(path).writeAsStringSync(
      '${jsonEncode(message('user', sidecar!.prompt, 'two'))}\n'
      '${jsonEncode(reply)}\n',
    );
    await nextLoad();
    expect(loads.last, Loaded.updated);
    expect(controller.session, path);
    expect(texts(), ['two', 'Reply to two']);
    expect(controller.sessions.map((s) => s.title), ['two', 'one']);

    // The next prompt goes on with the session.
    sidecar!.sent.clear();
    controller.send('three');
    await pumpEventQueue();
    expect(sidecar!.sent.single['session'], id);
    expect(sidecar!.sent.single.containsKey('fresh'), isFalse);
  });

  test('a new session that nothing was sent in is gone when another is '
      'picked', () async {
    write('a', _exchange('one'));
    await start();
    final a = controller.sessions.single;
    controller.newSession();
    await nextLoad();
    expect(controller.sessions, hasLength(2));

    controller.selectSession(a);
    await nextLoad();
    expect(controller.sessions, [a]);
    expect(controller.isNew, isFalse);
    expect(texts(), ['one', 'ls one', 'Reply to one']);
  });

  test('a new session that something is typed in is kept when another is '
      'picked, until what is typed is gone', () async {
    write('a', _exchange('one'));
    await start();
    final a = controller.sessions.single;
    controller.newSession();
    await nextLoad();
    final first = controller.sessions.first;
    controller.setTyped(first.path, true);

    controller.selectSession(a);
    await nextLoad();
    expect(controller.sessions, [first, a]);
    expect(controller.isNew, isFalse);

    // Another new session is made beside the one that is kept.
    controller.newSession();
    await nextLoad();
    final second = controller.sessions.first;
    expect(second, isNot(first));
    expect(controller.sessions, [second, first, a]);
    expect(controller.isNew, isTrue);

    // One that nothing is typed in goes when another is picked.
    controller.selectSession(first);
    await nextLoad();
    expect(controller.sessions, [first, a]);
    expect(controller.session, first.path);
    expect(controller.isNew, isTrue);
    expect(controller.exchanges, isEmpty);

    controller.setTyped(first.path, false);
    controller.selectSession(a);
    await nextLoad();
    expect(controller.sessions, [a]);
  });

  test('opens at a new session of the project that is named', () async {
    write('a', _exchange('one', cwd: '/home/me/dev/app'));
    File('${root.path}/-other/b.jsonl')
      ..parent.createSync()
      ..writeAsStringSync(
        '${_exchange('two', cwd: '/home/me/other').join('\n')}\n',
      );
    controller = SessionController(
      root: root.path,
      startProject: 'app',
      startNew: true,
      onLoaded: loads.add,
    );
    await pumpEventQueue();
    while (loads.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(loads, [Loaded.first]);
    expect(controller.isNew, isTrue);
    expect(controller.project, '/home/me/dev/app');
    expect(File(controller.session!).parent.path, '${root.path}/-proj');
    expect(controller.sessions, hasLength(3));
  });
}
