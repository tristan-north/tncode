import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tncode/paths.dart';
import 'package:tncode/conversation.dart';
import 'package:tncode/sessions.dart';

var _second = 0;

/// A timestamp a second later than the one before, so that the lines of a
/// transcript are in order.
String _stamp() => DateTime.utc(
  2026,
  1,
  1,
).add(Duration(seconds: _second++)).toIso8601String();

String _user(Object content, [Map<String, Object?> more = const {}]) =>
    jsonEncode({
      'type': 'user',
      'timestamp': _stamp(),
      'cwd': '/home/me/dev/app',
      'message': {'role': 'user', 'content': content},
      ...more,
    });

String _assistant(
  List<Map<String, Object?>> content, [
  Map<String, Object?> more = const {},
]) => jsonEncode({
  'type': 'assistant',
  'timestamp': _stamp(),
  'message': {
    'id': 'msg_$_second',
    'model': 'claude',
    'role': 'assistant',
    'content': content,
    'usage': {'input_tokens': 3, 'output_tokens': 4},
  },
  ...more,
});

Map<String, Object?> _text(String text) => {'type': 'text', 'text': text};

void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('tncode_sessions'));
  tearDown(() => root.deleteSync(recursive: true));

  /// Writes a transcript and returns its file.
  File write(String id, List<String> lines, {String project = '-proj'}) {
    final file = File('${root.path}/$project/$id.jsonl');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('${lines.join('\n')}\n');
    return file;
  }

  Future<SessionStore> load() async {
    final store = SessionStore(root: root.path);
    await store.refresh();
    return store;
  }

  Future<List<Exchange>> exchangesOf(List<String> lines) async {
    write('s', lines);
    final store = await load();
    return store.recentExchanges(store.sessions.single, 100);
  }

  /// A line of the conversation's chain.
  Map<String, Object?> at(String id, String? parent) => {
    'uuid': id,
    'parentUuid': parent,
  };

  /// A line that is no message, as Claude Code writes when a turn ends.
  String system(String id, String? parent) => jsonEncode({
    'type': 'system',
    'subtype': 'stop_hook_summary',
    ...at(id, parent),
  });

  group('the session list', () {
    test('names a session by its title, or else its first prompt', () async {
      write('prompted', [
        _user('<command-name>/clear</command-name>'),
        _user('Fix the\n  login   page'),
        _assistant([_text('Done.')]),
      ]);
      write('titled', [
        _user('Fix the login page'),
        jsonEncode({'type': 'ai-title', 'aiTitle': 'Login fix'}),
        jsonEncode({'type': 'ai-title', 'aiTitle': 'Login page fix'}),
      ]);
      write('renamed', [
        _user('Fix the login page'),
        jsonEncode({'type': 'custom-title', 'customTitle': 'Mine'}),
        jsonEncode({'type': 'ai-title', 'aiTitle': 'Login page fix'}),
      ]);
      write('command', [_user('<command-name>/clear</command-name>')]);

      final store = await load();
      final titles = {for (final s in store.sessions) s.id: s.title};
      expect(titles, {
        'prompted': 'Fix the login page',
        'titled': 'Login page fix',
        'renamed': 'Mine',
        'command': '/clear',
      });
    });

    test('takes the project from the transcript, or else its folder', () async {
      write('a', [_user('Hello')]);
      write('b', [
        jsonEncode({
          'type': 'user',
          'timestamp': _stamp(),
          'message': {'content': 'Hello'},
        }),
      ], project: '-home-me-other');

      final store = await load();
      final projects = {for (final s in store.sessions) s.id: s.projectDir};
      expect(projects, {'a': '/home/me/dev/app', 'b': '-home-me-other'});
    });

    test('is ordered by the last message of the conversation', () async {
      write('old', [_user('First')]);
      write('new', [_user('Second')]);
      // Neither of these is something that was said in the old session.
      write('old', [
        _user('First'),
        _user('A note to Claude', {'isMeta': true}),
        _assistant([_text('From a subagent')], {'isSidechain': true}),
      ]);
      // Written after the lines above, but dated before them.
      final last = DateTime.utc(2026, 1, 1).add(Duration(seconds: _second));
      write('new', [
        _user('Second'),
        jsonEncode({
          'type': 'assistant',
          'timestamp': last.toIso8601String(),
          'message': {
            'content': [_text('Reply')],
          },
        }),
      ]);

      final store = await load();
      expect([for (final s in store.sessions) s.id], ['new', 'old']);
      expect(store.sessions.first.lastActivity.toUtc(), last);
    });

    test('counts what a command said as the last message', () async {
      final last = DateTime.utc(2027, 1, 1);
      write('s', [
        _user('/code-review'),
        jsonEncode({
          'type': 'system',
          'subtype': 'local_command',
          'content': '<local-command-stdout>Found 8.</local-command-stdout>',
          'timestamp': last.toIso8601String(),
        }),
      ]);
      final store = await load();
      expect(store.sessions.single.lastActivity.toUtc(), last);
    });

    test('leaves out a transcript in which nothing was said', () async {
      write('empty', [
        _user('A note to Claude', {'isMeta': true}),
        jsonEncode({'type': 'summary', 'summary': 'Nothing'}),
      ]);
      write('real', [_user('Hello')]);

      final store = await load();
      expect([for (final s in store.sessions) s.id], ['real']);
    });

    test('reads again only when a transcript has changed', () async {
      final file = write('s', [_user('One')]);
      final store = await load();
      final before = store.sessions.single;
      expect(await store.refresh(), isFalse);
      expect(store.sessions.single, same(before));

      file.writeAsStringSync('${_user('Two')}\n', mode: FileMode.append);
      expect(await store.refresh(), isTrue);
      expect(store.sessions.single, isNot(same(before)));

      file.deleteSync();
      expect(await store.refresh(), isTrue);
      expect(store.sessions, isEmpty);
    });
  });

  group('the exchanges of a session', () {
    test('are each a prompt and what followed it', () async {
      final exchanges = await exchangesOf([
        _user('One'),
        _assistant([
          {'type': 'thinking', 'thinking': ' Hmm. '},
          _text('First reply'),
        ]),
        _user([_text('Two')]),
        _assistant([_text('Second reply')]),
        _assistant([_text('From a subagent')], {'isSidechain': true}),
      ]);

      expect(exchanges, hasLength(2));
      expect(exchanges[0].prompt.text, 'One');
      expect(exchanges[0].prompt.id, '#0');
      expect(
        [for (final e in exchanges[0].replies) (e.kind, e.text)],
        [(EntryKind.thinking, 'Hmm.'), (EntryKind.assistant, 'First reply')],
      );
      expect(exchanges[1].prompt.text, 'Two');
      expect(exchanges[1].prompt.id, '#3');
      expect(exchanges[1].replies.single.text, 'Second reply');
    });

    test('give a tool call its result', () async {
      final long = 'x' * 20005;
      final exchanges = await exchangesOf([
        _user('Run them'),
        _assistant([
          {
            'type': 'tool_use',
            'id': 'a',
            'name': 'Bash',
            'input': {'command': 'ls\n  -l', 'description': 'List'},
          },
          {
            'type': 'tool_use',
            'id': 'b',
            'name': 'Read',
            'input': {'file_path': '/tmp/f'},
          },
          {
            'type': 'tool_use',
            'id': 'c',
            'name': 'Bash',
            'input': {'command': 'yes'},
          },
        ]),
        _user([
          {
            'type': 'tool_result',
            'tool_use_id': 'a',
            'content': '\x1B[1mfile\x1B[0m\n',
          },
          {
            'type': 'tool_result',
            'tool_use_id': 'b',
            'is_error': true,
            'content': [
              _text('No such file'),
              {'type': 'image'},
            ],
          },
          {'type': 'tool_result', 'tool_use_id': 'c', 'content': long},
        ]),
      ]);

      final [bash, read, yes] = exchanges.single.replies;
      expect(bash.kind, EntryKind.tool);
      expect(bash.toolName, 'Bash');
      // What the call is for, and the command for when it is opened.
      expect(bash.text, 'List');
      expect(bash.toolInput, 'ls\n  -l');
      expect(bash.toolResult, 'file');
      expect(bash.toolError, isFalse);

      expect(read.text, '/tmp/f');
      expect(read.toolInput, '/tmp/f');
      expect(read.toolResult, 'No such file\n[image]');
      expect(read.toolError, isTrue);

      expect(yes.toolResult, '${'x' * 20000}\n… (5 more characters)');
    });

    test('show what was typed or seen, not how it is stored', () async {
      final exchanges = await exchangesOf([
        _user(
          'Hello <system-reminder>Be good.</system-reminder>\n'
          '<system-reminder>Really.</system-reminder>',
        ),
        _assistant([_text('Hi')]),
        _user('<local-command-caveat>Not a request.</local-command-caveat>'),
        _user(
          '<command-name>/model</command-name>'
          '<command-args>opus</command-args>',
        ),
        _user('<local-command-stdout>\x1B[2mSet\x1B[0m</local-command-stdout>'),
        _user('<local-command-stdout></local-command-stdout>'),
        _assistant([_text('Noted')]),
        _user('<bash-input>ls</bash-input>'),
        _user('<bash-stdout>a.txt</bash-stdout>'),
        _user(
          '<task-notification><summary>Build done</summary>'
          '</task-notification>',
        ),
        _assistant([_text('Good')]),
        _user('Long ago\n\nwe spoke.', {'isCompactSummary': true}),
      ]);

      expect(
        [
          for (final exchange in exchanges)
            [
              exchange.prompt.text,
              for (final e in exchange.replies) (e.kind, e.text),
            ],
        ],
        [
          ['Hello', (EntryKind.assistant, 'Hi')],
          [
            '/model opus',
            (EntryKind.output, 'Set'),
            (EntryKind.assistant, 'Noted'),
          ],
          [
            '! ls',
            (EntryKind.output, 'a.txt'),
            (EntryKind.note, 'Build done'),
            (EntryKind.assistant, 'Good'),
            (EntryKind.note, 'Long ago\n\nwe spoke.'),
          ],
        ],
      );
    });

    test('leave out a command that nothing answered', () async {
      final exchanges = await exchangesOf([
        _user('<command-name>/clear</command-name>'),
        _user('<local-command-stdout></local-command-stdout>'),
        _user('Hello'),
        _user('<command-name>/model</command-name>'),
        _user('<local-command-stdout>Set</local-command-stdout>'),
        _user('<bash-input>ls</bash-input>'),
      ]);
      expect([for (final e in exchanges) e.prompt.text], ['Hello', '/model']);
    });

    test('show what a command that Claude Code ran said', () async {
      // /code-review runs in a subagent, and its findings are kept in a
      // line that is no message.
      String output(String id, String parent, String text) => jsonEncode({
        'type': 'system',
        'subtype': 'local_command',
        'content': text,
        'level': 'info',
        'timestamp': _stamp(),
        'isMeta': false,
        ...at(id, parent),
      });
      final exchanges = await exchangesOf([
        _user('<local-command-caveat>Not a request.</local-command-caveat>', {
          'isMeta': true,
          ...at('c1', null),
        }),
        _user('/code-review the branch', at('u1', 'c1')),
        output(
          'o1',
          'u1',
          '<local-command-stdout>Found 8.</local-command-stdout>',
        ),
        _user('/clear', at('u2', 'o1')),
        output('o2', 'u2', '<local-command-stdout></local-command-stdout>'),
      ]);
      final reply = exchanges.single.replies.single;
      expect(exchanges.single.prompt.text, '/code-review the branch');
      // As the Agent SDK sends it while the command runs: a message of
      // Claude's with the same id.
      expect(
        (reply.kind, reply.text, reply.id),
        (EntryKind.assistant, 'Found 8.', 'o1/0'),
      );
    });

    test('read the size of an attached image from its header', () async {
      // The signature of a PNG and the start of its first chunk.
      final png = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
        0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52,
        0, 0, 0x02, 0x80, 0, 0, 0x01, 0xE0,
      ];
      Map<String, Object?> image(List<int> bytes) => {
        'type': 'image',
        'source': {'type': 'base64', 'data': base64Encode(bytes)},
      };
      final exchanges = await exchangesOf([
        _user([_text('Look'), image(png)]),
        _user([
          image([1, 2, 3]),
        ]),
      ]);

      final shown = exchanges[0].prompt.images.single;
      expect((shown.width, shown.height), (640, 480));
      expect(shown.bytes, png);

      expect(exchanges[1].prompt.text, '');
      final unknown = exchanges[1].prompt.images.single;
      expect((unknown.width, unknown.height), (null, null));
    });

    test('skip a line that is not whole', () async {
      final exchanges = await exchangesOf([
        _user('Hello'),
        _assistant([_text('Hi')]),
        '{"type":"assistant","message":{"content":[{"type":"text","te',
      ]);
      expect(exchanges.single.replies.single.text, 'Hi');
    });

    test('are as many as asked for, not counting bare commands', () async {
      write('s', [
        for (var i = 1; i <= 4; i++) ...[
          _user('Prompt $i'),
          _assistant([_text('Reply $i')]),
        ],
        _user('/clear'),
        _user('/clear'),
        _user('Prompt 5'),
        _assistant([_text('Reply 5')]),
        _user('/clear'),
      ]);
      final store = await load();
      final recent = await store.recentExchanges(store.sessions.single, 3);
      expect(
        [for (final e in recent) e.prompt.text],
        ['Prompt 3', 'Prompt 4', 'Prompt 5'],
      );
      expect(
        [for (final e in recent) e.replies.single.text],
        ['Reply 3', 'Reply 4', 'Reply 5'],
      );
      final all = await store.recentExchanges(store.sessions.single, 9);
      expect(all.length, 5);
    });

    test('are the latest ones, and the same until they change', () async {
      final file = write('s', [
        for (var i = 1; i <= 5; i++) ...[
          _user('Prompt $i'),
          _assistant([_text('Reply $i')]),
        ],
      ]);
      final store = await load();
      final session = store.sessions.single;
      final recent = await store.recentExchanges(session, 2);
      expect([for (final e in recent) e.prompt.text], ['Prompt 4', 'Prompt 5']);
      expect(recent.first.session.path, session.path);

      final again = await store.recentExchanges(session, 2);
      expect(again.first, same(recent.first));

      file.writeAsStringSync('${_user('Prompt 6')}\n', mode: FileMode.append);
      await store.refresh();
      final changed = await store.recentExchanges(store.sessions.single, 2);
      expect(
        [for (final e in changed) e.prompt.text],
        ['Prompt 5', 'Prompt 6'],
      );
    });
  });

  group('a transcript that was rewound', () {
    // The second prompt and the third were left behind by the fourth, which
    // follows the end of the first prompt's turn.
    List<String> rewound() => [
      _user('One', at('u1', null)),
      _assistant([_text('First')], at('a1', 'u1')),
      system('s1', 'a1'),
      _user('Two', at('u2', 's1')),
      _assistant([_text('Second')], at('a2', 'u2')),
      _user('Three', at('u3', 'a2')),
      _assistant([_text('Third')], at('a3', 'u3')),
      _user('Four', at('u4', 's1')),
      _assistant([_text('Fourth')], at('a4', 'u4')),
    ];

    test('has no exchanges that were left behind', () async {
      final exchanges = await exchangesOf(rewound());
      expect([for (final e in exchanges) e.prompt.text], ['One', 'Four']);
      expect(exchanges.last.replies.single.text, 'Fourth');
    });

    test('is read further back for as many exchanges as asked', () async {
      write('s', rewound());
      final store = await load();
      final exchanges = await store.recentExchanges(store.sessions.single, 2);
      expect([for (final e in exchanges) e.prompt.text], ['One', 'Four']);
    });

    test('keeps what follows an older line of its own turn', () async {
      Map<String, Object?> call(String id) => {
        'type': 'tool_use',
        'id': id,
        'name': 'Bash',
        'input': {'command': id},
      };
      Map<String, Object?> result(String id) => {
        'type': 'tool_result',
        'tool_use_id': id,
        'content': 'out of $id',
      };
      // Two calls made at once: each result follows its own call.
      final exchanges = await exchangesOf([
        _user('Run both', at('u1', null)),
        _assistant([call('t1')], at('a1', 'u1')),
        _assistant([call('t2')], at('a2', 'a1')),
        _user([result('t1')], at('r1', 'a1')),
        _user([result('t2')], at('r2', 'a2')),
        _assistant([_text('Done')], at('a3', 'r2')),
      ]);
      final replies = exchanges.single.replies;
      expect(
        [for (final e in replies) e.toolResult],
        ['out of t1', 'out of t2', null],
      );
    });

    test('offers its prompts to rewind to, with what each follows', () async {
      write('s', [
        ...rewound(),
        _user('<command-name>/clear</command-name>', at('u5', 'a4')),
        _user('/model opus', at('u6', 'u5')),
        jsonEncode({
          'type': 'system',
          'subtype': 'local_command',
          'content': '<local-command-stdout>Set</local-command-stdout>',
          ...at('o6', 'u6'),
        }),
        _user('<command-name>/clear</command-name>', at('u7', 'o6')),
      ]);
      final store = await load();
      final points = await store.rewindPoints(store.sessions.single);
      expect(
        [for (final p in points) (p.id, p.parent, p.text)],
        [
          ('u1', null, 'One'),
          ('u4', 's1', 'Four'),
          ('u6', 'u5', '/model opus'),
        ],
      );
      expect(points.first.time, isNotNull);
    });
  });

  group('a transcript that grows', () {
    void add(File file, List<String> lines) =>
        file.writeAsStringSync('${lines.join('\n')}\n', mode: FileMode.append);

    Map<String, Object?> call(String id) => {
      'type': 'tool_use',
      'id': id,
      'name': 'Bash',
      'input': {'command': id},
    };

    /// The latest exchanges, as many as three, after reading what is new.
    Future<List<Exchange>> recent(SessionStore store) async {
      await store.refresh();
      return store.recentExchanges(store.sessions.single, 3);
    }

    test('keeps the exchanges that nothing was added to', () async {
      final file = write('s', [
        _user('One', at('u1', null)),
        _assistant([_text('First')], at('a1', 'u1')),
        _user('Two', at('u2', 'a1')),
        _assistant([call('t1')], at('a2', 'u2')),
      ]);
      final store = await load();
      final before = await recent(store);

      add(file, [
        _user([
          {'type': 'tool_result', 'tool_use_id': 't1', 'content': 'out'},
        ], at('r1', 'a2')),
        _assistant([_text('Second')], at('a3', 'r1')),
      ]);
      var after = await recent(store);
      expect(after.first, same(before.first));
      expect(after.last, isNot(same(before.last)));
      expect(after.last.prompt, same(before.last.prompt));
      // The call that got its result is another entry with the same name.
      final called = after.last.replies.first;
      expect(called, isNot(same(before.last.replies.first)));
      expect(called.id, 't1');
      expect(called.toolInput, 't1');
      expect(called.toolResult, 'out');
      expect(before.last.replies.single.toolResult, isNull);
      expect(after.last.replies.last.text, 'Second');

      add(file, [
        system('s1', 'a3'),
        _user('Three', at('u3', 's1')),
        _user('Four', at('u4', 'u3')),
      ]);
      final later = await recent(store);
      expect([for (final e in later) e.prompt.text], ['Two', 'Three', 'Four']);
      expect(later.first, same(after.last));
      after = later;

      // A line that is no message changes nothing on the page.
      add(file, [system('s2', 'u4')]);
      final still = await recent(store);
      expect(still.length, 3);
      for (final (i, exchange) in still.indexed) {
        expect(exchange, same(after[i]));
      }
    });

    test('shows a command once Claude has answered it', () async {
      final file = write('s', [
        _user('One', at('u1', null)),
        _assistant([_text('First')], at('a1', 'u1')),
        _user('/compact', at('u2', 'a1')),
      ]);
      final store = await load();
      expect([for (final e in await recent(store)) e.prompt.text], ['One']);

      add(file, [
        _assistant([_text('Done')], at('a2', 'u2')),
      ]);
      final after = await recent(store);
      expect([for (final e in after) e.prompt.text], ['One', '/compact']);
      expect(after.first.replies.single.text, 'First');
      expect(after.last.replies.single.text, 'Done');
    });

    test('takes a line only when it is whole', () async {
      final file = write('s', [_user('One', at('u1', null))]);
      final store = await load();
      await recent(store);

      final reply = _assistant([_text('First')], at('a1', 'u1'));
      file.writeAsStringSync(reply.substring(0, 40), mode: FileMode.append);
      expect((await recent(store)).single.replies, isEmpty);
      file.writeAsStringSync('${reply.substring(40)}\n', mode: FileMode.append);
      expect((await recent(store)).single.replies.single.text, 'First');
    });

    test('leaves out what a rewind left behind', () async {
      final file = write('s', [
        _user('One', at('u1', null)),
        _assistant([_text('First')], at('a1', 'u1')),
        _user('Two', at('u2', 'a1')),
        _assistant([_text('Second')], at('a2', 'u2')),
      ]);
      final store = await load();
      await recent(store);

      add(file, [
        _user('Three', at('u3', 'a1')),
        _assistant([_text('Third')], at('a3', 'u3')),
      ]);
      final after = await recent(store);
      expect([for (final e in after) e.prompt.text], ['One', 'Three']);
    });

    test('has its new title, on every exchange', () async {
      final file = write('s', [
        _user('One', at('u1', null)),
        _assistant([_text('First')], at('a1', 'u1')),
        _user('Two', at('u2', 'a1')),
      ]);
      final store = await load();
      await recent(store);
      expect(store.sessions.single.title, 'One');

      add(file, [
        jsonEncode({'type': 'ai-title', 'aiTitle': 'Counting'}),
      ]);
      final after = await recent(store);
      expect(store.sessions.single.title, 'Counting');
      expect(
        [for (final e in after) e.session.title],
        ['Counting', 'Counting'],
      );
    });

    test('is read afresh when it is another file', () async {
      final file = write('s', [
        _user('One', at('u1', null)),
        _assistant([_text('First')], at('a1', 'u1')),
      ]);
      final store = await load();
      await recent(store);

      // Longer than it was, and not the same up to where it was read.
      file.writeAsStringSync(
        '${[
          _user('Other', at('v1', null)),
          _assistant([_text('Reply')], at('b1', 'v1')),
          _user('More', at('v2', 'b1')),
        ].join('\n')}\n',
      );
      final after = await recent(store);
      expect(store.sessions.single.title, 'Other');
      expect([for (final e in after) e.prompt.text], ['Other', 'More']);
      expect(after.first.replies.single.text, 'Reply');
    });

    test('is read from its end however long its lines are', () async {
      // Longer than what is read of the file at a time.
      final long = 'x' * 700000;
      write('s', [
        _user('One', at('u1', null)),
        _assistant([_text(long)], at('a1', 'u1')),
        _user('Two', at('u2', 'a1')),
        _assistant([_text('Second')], at('a2', 'u2')),
        _user('Three', at('u3', 'a2')),
      ]);
      final store = await load();
      final exchanges = await recent(store);
      expect(
        [for (final e in exchanges) e.prompt.text],
        ['One', 'Two', 'Three'],
      );
      expect(exchanges.first.replies.single.text, long);
    });
  });

  group('a session that is rewound here', () {
    void add(File file, List<String> lines) =>
        file.writeAsStringSync('${lines.join('\n')}\n', mode: FileMode.append);

    Future<List<String>> prompts(SessionStore store) async {
      await store.refresh();
      final recent = await store.recentExchanges(store.sessions.single, 3);
      return [for (final e in recent) e.prompt.text];
    }

    /// Four prompts, each of which follows the reply to the one before.
    List<String> four() => [
      for (final (i, name) in ['One', 'Two', 'Three', 'Four'].indexed) ...[
        _user(name, at('u${i + 1}', i == 0 ? null : 'a$i')),
        _assistant([_text('Reply to $name')], at('a${i + 1}', 'u${i + 1}')),
      ],
    ];

    test('ends where it was rewound to, and is read further back', () async {
      write('s', four());
      final store = await load();
      final path = store.sessions.single.path;
      expect(await prompts(store), ['Two', 'Three', 'Four']);
      expect(store.resumeAt(path), isNull);

      store.rewind(store.sessions.single, 'a3');
      expect(store.resumeAt(path), 'a3');
      expect(await prompts(store), ['One', 'Two', 'Three']);
      store.rewind(store.sessions.single, 'a1');
      expect(await prompts(store), ['One']);
      final points = await store.rewindPoints(store.sessions.single);
      expect([for (final p in points) p.id], ['u1']);
      expect(store.resumeAt(path), 'a1');
    });

    test('stays so while nothing is said in it', () async {
      final file = write('s', four());
      final store = await load();
      store.rewind(store.sessions.single, 'a2');
      expect(await prompts(store), ['One', 'Two']);

      add(file, [
        jsonEncode({'type': 'ai-title', 'aiTitle': 'Counting'}),
      ]);
      expect(await prompts(store), ['One', 'Two']);
      expect(store.sessions.single.title, 'Counting');
      expect(store.resumeAt(store.sessions.single.path), 'a2');
    });

    test('is as its transcript tells once that goes on from there', () async {
      final file = write('s', four());
      final store = await load();
      store.rewind(store.sessions.single, 'a2');
      expect(await prompts(store), ['One', 'Two']);

      add(file, [_user('Five', at('u5', 'a2'))]);
      expect(await prompts(store), ['One', 'Two', 'Five']);
      expect(store.resumeAt(store.sessions.single.path), isNull);
      expect(store.takeOvertaken(store.sessions.single.path), isFalse);
      add(file, [
        _assistant([_text('Reply to Five')], at('a5', 'u5')),
        _user('Six', at('u6', 'a5')),
      ]);
      expect(await prompts(store), ['Two', 'Five', 'Six']);
    });

    test('is not rewound once its transcript goes on from its end', () async {
      final file = write('s', four());
      final store = await load();
      store.rewind(store.sessions.single, 'a2');
      expect(await prompts(store), ['One', 'Two']);

      // As when Claude Code is used there meanwhile.
      add(file, [_user('Five', at('u5', 'a4'))]);
      expect(await prompts(store), ['Three', 'Four', 'Five']);
      final path = store.sessions.single.path;
      expect(store.resumeAt(path), isNull);
      // Which is told once.
      expect(store.takeOvertaken(path), isTrue);
      expect(store.takeOvertaken(path), isFalse);
    });

    test('tells so however much was said from its end since', () async {
      final file = write('s', four());
      final store = await load();
      store.rewind(store.sessions.single, 'a2');
      expect(await prompts(store), ['One', 'Two']);

      // More prompts than are read for the page.
      add(file, [
        for (var i = 5; i < 12; i++) ...[
          _user('Prompt $i', at('u$i', 'a${i - 1}')),
          _assistant([_text('Reply $i')], at('a$i', 'u$i')),
        ],
      ]);
      expect(await prompts(store), ['Prompt 9', 'Prompt 10', 'Prompt 11']);
      expect(store.takeOvertaken(store.sessions.single.path), isTrue);
    });
  });

  test('a home directory at the start of a path is shortened', () {
    final home = homeDir();
    if (home == null || home == '/') return;
    expect(shortenHome(home), '~');
    expect(shortenHome('$home/dev/app'), '~/dev/app');
    expect(shortenHome('${home}er/dev'), '${home}er/dev');
    expect(shortenHome('/elsewhere'), '/elsewhere');
  });
}
