import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tncode/agent.dart';
import 'package:tncode/conversation.dart';
import 'package:tncode/sessions.dart';
import 'package:tncode/sidecar.dart';

/// Stands in for the sidecar: keeps what the agent sends, and says what the
/// test has it say.
class FakeSidecar implements Sidecar {
  FakeSidecar(this.say, this.exit);

  final void Function(Map<String, dynamic>) say;
  final void Function(String) exit;
  final sent = <Map<String, Object?>>[];
  bool killed = false;

  @override
  void send(Map<String, Object?> message) => sent.add(message);

  @override
  void kill() => killed = true;

  /// The id of the prompt that was sent last.
  Object? get prompt => sent.lastWhere((m) => m['type'] == 'send')['prompt'];

  /// Says something of the given type about the session that a prompt was
  /// sent to last, as its Claude Code.
  void about(String type, [Map<String, Object?> more = const {}]) {
    final last = sent.lastWhere((m) => m['type'] == 'send');
    say({
      'type': type,
      'session': last['session'],
      'code': last['code'],
      ...more,
    });
  }

  /// What was sent of the given type.
  List<Map<String, Object?>> sentOf(String type) => [
    for (final message in sent)
      if (message['type'] == type) message,
  ];

  /// Says a message of the SDK for the session that a prompt was sent to
  /// last.
  void message(Map<String, dynamic> message) =>
      about('message', {'message': message});
}

final _session = SessionInfo(
  id: 'abc',
  path: '/sessions/abc.jsonl',
  title: 'A session',
  projectDir: Directory.systemTemp.path,
  lastActivity: DateTime(2026),
);

Map<String, dynamic> _assistant(String text) => {
  'type': 'assistant',
  'parent_tool_use_id': null,
  'message': {
    'content': [
      {'type': 'text', 'text': text},
    ],
  },
};

const _result = {'type': 'result', 'subtype': 'success'};

void main() {
  late Agent agent;
  late List<FakeSidecar> sidecars;
  String? startFailure;
  var changes = 0;

  setUp(() {
    sidecars = [];
    startFailure = null;
    changes = 0;
    agent = Agent(
      start: ({required onMessage, required onExit}) async {
        if (startFailure != null) throw SidecarException(startFailure!);
        sidecars.add(FakeSidecar(onMessage, onExit));
        return sidecars.last;
      },
    )..addListener(() => changes++);
  });
  tearDown(() => agent.dispose());

  List<String> replies() => [
    for (final entry in agent.turnFor(_session.path)!.replies) entry.text,
  ];

  test('sends a prompt and shows what comes back', () async {
    final sending = agent.send(_session, 'Hello');
    // The prompt is shown at once.
    expect(agent.turnFor(_session.path)!.prompt.text, 'Hello');
    expect(agent.busyIn(_session.path), isTrue);
    await sending;

    expect(sidecars.single.sent, [
      {
        'type': 'send',
        'prompt': agent.turnFor(_session.path)!.id,
        'text': 'Hello',
        'cwd': _session.projectDir,
        'session': 'abc',
        'code': 1,
      },
    ]);
    sidecars.single.message(_assistant('Hi'));
    expect(replies(), ['Hi']);
    expect(agent.busyIn(_session.path), isTrue);

    sidecars.single.message(_result);
    expect(agent.busyIn(_session.path), isFalse);
    expect(agent.turnFor(_session.path), isNotNull);
    expect(replies(), ['Hi']);
  });

  test('sends the images of a prompt, and shows them', () async {
    final image = Uint8List.fromList([1, 2, 3]);
    await agent.send(_session, 'Look', images: [image]);
    expect(sidecars.single.sent.single['images'], [
      {'mediaType': 'image/png', 'data': 'AQID'},
    ]);
    expect(agent.turnFor(_session.path)!.prompt.images.single.bytes, image);

    sidecars.single.message(_result);
    await agent.send(_session, 'No image');
    expect(sidecars.single.sent.last.containsKey('images'), isFalse);
  });

  test('sessions are at work at once, each with its own turn', () async {
    final other = SessionInfo(
      id: 'def',
      path: '/sessions/def.jsonl',
      title: 'Another session',
      projectDir: Directory.systemTemp.path,
      lastActivity: DateTime(2026),
    );
    final sidecar = (await agent.start().then((_) => sidecars.single));
    await agent.send(_session, 'One');
    await agent.send(other, 'Two');
    const one = 'abc', two = 'def';
    expect(sidecar.sent.map((m) => m['session']), [one, two]);

    Map<String, Object?> ask(int request, String question) => {
      'request': request,
      'tool': 'AskUserQuestion',
      'input': {
        'questions': [
          {'question': question},
        ],
      },
    };
    void say(String session, String type, Map<String, Object?> more) =>
        sidecar.say({
          'type': type,
          'session': session,
          'code': session == one ? 1 : 2,
          ...more,
        });

    say(one, 'message', {'message': _assistant('For one')});
    say(two, 'message', {'message': _assistant('For two')});
    say(one, 'ask', ask(1, 'First?'));
    say(two, 'ask', ask(2, 'Second?'));
    expect(replies(), ['For one']);
    expect(agent.turnFor(other.path)!.replies.single.text, 'For two');
    expect(agent.questionsFor(_session.path)!.questions.single.text, 'First?');
    expect(agent.questionsFor(other.path)!.questions.single.text, 'Second?');

    agent.dismissQuestions(other.path);
    expect(sidecar.sent.last['request'], 2);
    expect(agent.questionsFor(_session.path), isNotNull);

    // One ends, with what it expects next, and the other goes on.
    say(one, 'message', {'message': _result});
    say(one, 'message', {
      'message': {'type': 'prompt_suggestion', 'suggestion': 'Go on'},
    });
    expect(agent.busyIn(_session.path), isFalse);
    expect(agent.questionsFor(_session.path), isNull);
    expect(agent.suggestionFor(_session.path), 'Go on');
    expect(agent.busyIn(other.path), isTrue);
    expect(agent.suggestionFor(other.path), isNull);

    sidecar.exit('exit code 1');
    expect(agent.busyIn(other.path), isFalse);
    expect(agent.turnFor(other.path)!.replies.last.kind, EntryKind.problem);
    // A turn that was over stays as it was.
    expect(replies(), ['For one']);
  });

  test('does not send to a session while Claude is at work in it', () async {
    await agent.send(_session, 'One');
    await agent.send(_session, 'Two');
    expect(sidecars.single.sent, hasLength(1));
    expect(agent.turnFor(_session.path)!.prompt.text, 'One');
  });

  test(
    'tells of streamed text a little later, and of the rest at once',
    () async {
      await agent.send(_session, 'Hello');
      final sidecar = sidecars.single;
      Map<String, dynamic> event(Map<String, dynamic> event) => {
        'type': 'stream_event',
        'event': event,
      };
      sidecar.message(
        event({
          'type': 'content_block_start',
          'content_block': {'type': 'text'},
        }),
      );
      changes = 0;
      for (final word in ['a ', 'b ', 'c']) {
        sidecar.message(
          event({
            'type': 'content_block_delta',
            'delta': {'type': 'text_delta', 'text': word},
          }),
        );
      }
      expect(changes, 0);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(changes, 1);
      expect(replies(), ['a b c']);

      sidecar.message(_assistant('a b c d'));
      expect(changes, 2);
    },
  );

  test(
    'keeps the suggestion that follows the result, until the next prompt',
    () async {
      await agent.send(_session, 'Hello');
      final sidecar = sidecars.single;
      sidecar.message(_result);
      sidecar.message({'type': 'prompt_suggestion', 'suggestion': ' Go on '});

      expect(agent.suggestionFor(_session.path), 'Go on');
      expect(agent.suggestionFor('/sessions/other.jsonl'), isNull);

      await agent.send(_session, 'Go on');
      expect(agent.suggestionFor(_session.path), isNull);
      // One that comes late, for the turn before, is not shown.
      sidecar.message({'type': 'prompt_suggestion', 'suggestion': 'Stale'});
      expect(agent.suggestionFor(_session.path), isNull);
    },
  );

  test('asks the questions of AskUserQuestion and gives the answers', () async {
    await agent.send(_session, 'Hello');
    final sidecar = sidecars.single;
    final input = {
      'questions': [
        {
          'question': 'Which colour?',
          'header': 'Colour',
          'multiSelect': false,
          'options': [
            {'label': 'Red', 'description': 'Warm'},
            {'label': 'Blue'},
            'odd',
          ],
        },
        {'header': 'No question'},
      ],
    };
    sidecar.about('ask', {
      'request': 7,
      'tool': 'AskUserQuestion',
      'input': input,
    });

    final question = agent.questionsFor(_session.path)!.questions.single;
    expect(question.text, 'Which colour?');
    expect(question.header, 'Colour');
    expect(question.multiSelect, isFalse);
    expect(question.options, [
      (label: 'Red', description: 'Warm'),
      (label: 'Blue', description: ''),
    ]);

    agent.answer(_session.path, {'Which colour?': 'Blue'});
    expect(agent.questionsFor(_session.path), isNull);
    expect(sidecar.sent.last, {
      'type': 'reply',
      'request': 7,
      'result': {
        'behavior': 'allow',
        'updatedInput': {
          ...input,
          'answers': {'Which colour?': 'Blue'},
        },
      },
    });
  });

  test('questions can be dismissed', () async {
    await agent.send(_session, 'Hello');
    sidecars.single.about('ask', {
      'request': 7,
      'tool': 'AskUserQuestion',
      'input': {
        'questions': [
          {'question': 'Which colour?'},
        ],
      },
    });
    agent.dismissQuestions(_session.path);
    expect(agent.questionsFor(_session.path), isNull);
    final reply = sidecars.single.sent.last;
    expect(reply['request'], 7);
    expect((reply['result'] as Map)['behavior'], 'deny');
  });

  test('does not allow a tool that asks for permission', () async {
    await agent.send(_session, 'Hello');
    sidecars.single.about('ask', {
      'request': 8,
      'tool': 'Bash',
      'input': {'command': 'rm -rf /'},
    });
    expect(agent.questionsFor(_session.path), isNull);
    final reply = sidecars.single.sent.last;
    expect(reply['request'], 8);
    expect((reply['result'] as Map)['behavior'], 'deny');
  });

  test('does not take the questions of a turn that is over', () async {
    await agent.send(_session, 'Hello');
    sidecars.single.message(_result);
    sidecars.single.about('ask', {
      'request': 9,
      'tool': 'AskUserQuestion',
      'input': {
        'questions': [
          {'question': 'Which colour?'},
        ],
      },
    });
    expect(agent.questionsFor(_session.path), isNull);
    final reply = sidecars.single.sent.last;
    expect(reply['request'], 9);
    expect((reply['result'] as Map)['behavior'], 'deny');
  });

  test(
    'a sidecar that stops ends the turn, and the next prompt starts another',
    () async {
      await agent.send(_session, 'Hello');
      sidecars.single.about('ask', {
        'request': 7,
        'tool': 'AskUserQuestion',
        'input': {
          'questions': [
            {'question': 'Which colour?'},
          ],
        },
      });
      sidecars.single.exit('exit code 1');

      expect(agent.busyIn(_session.path), isFalse);
      expect(agent.questionsFor(_session.path), isNull);
      expect(agent.problem, contains('exit code 1'));
      expect(
        agent.turnFor(_session.path)!.replies.single.kind,
        EntryKind.problem,
      );

      await agent.send(_session, 'Again');
      expect(sidecars, hasLength(2));
      expect(agent.problem, isNull);
      expect(sidecars.last.sent.single['text'], 'Again');
      expect(agent.busyIn(_session.path), isTrue);
    },
  );

  test('says why a sidecar could not start', () async {
    startFailure = 'Could not start node';
    await agent.send(_session, 'Hello');
    expect(agent.problem, 'Could not start node');
    expect(agent.busyIn(_session.path), isFalse);
    expect(replies(), ['Could not start node']);

    // A sidecar that starts and finds no claude says so, then stops.
    startFailure = null;
    await agent.start();
    sidecars.single.say({'type': 'fatal', 'message': 'There is no claude'});
    sidecars.single.exit('exit code 1');
    expect(agent.problem, 'There is no claude');
  });

  test('says when the SDK was made for another Claude Code', () async {
    await agent.start();
    final sidecar = sidecars.single;
    sidecar.say({
      'type': 'ready',
      'claudeVersion': '2.1.340',
      'sdkMadeFor': '2.1.327',
    });
    expect(agent.notice, allOf(contains('2.1.340'), contains('2.1.327')));
    expect(agent.problem, isNull);

    sidecar.say({
      'type': 'ready',
      'claudeVersion': '2.1.340',
      'sdkMadeFor': '2.1.340',
    });
    expect(agent.notice, isNull);
    // A version that could not be found out is not a difference.
    sidecar.say({
      'type': 'ready',
      'claudeVersion': null,
      'sdkMadeFor': '2.1.3',
    });
    expect(agent.notice, isNull);
  });

  test('an error of the SDK ends the turn', () async {
    await agent.send(_session, 'Hello');
    sidecars.single.about('error', {'message': 'Boom'});
    expect(agent.busyIn(_session.path), isFalse);
    expect(replies(), ['Boom']);
  });

  group('usage', () {
    const context = {'percentage': 5, 'model': 'claude-fable-5-2'};
    const limits = {
      'rate_limits': {
        'five_hour': {'utilization': 17},
      },
    };
    const asked = {'type': 'usage', 'cwd': '/tmp', 'session': 'abc'};

    test('is asked of the sidecar, and held', () async {
      await agent.start();
      final sidecar = sidecars.single;
      await agent.loadUsage(_session);
      // It is asked for once at a time.
      await agent.loadUsage(_session);
      expect(sidecar.sent, [
        {...asked, 'cwd': _session.projectDir},
      ]);
      expect(agent.contextFor(_session.path), isNull);
      expect(agent.plan, isNull);

      sidecar.say({
        'type': 'usage',
        'session': 'abc',
        'context': context,
        'usage': limits,
      });
      expect(agent.contextFor(_session.path)!.percent, 5);
      expect(agent.contextFor('/sessions/other.jsonl'), isNull);
      expect(agent.plan!.fiveHours!.percent, 17);
      expect(changes, 1);

      // What could not be found out leaves what is known.
      await agent.loadUsage(_session);
      sidecar.say({
        'type': 'usage',
        'session': 'abc',
        'context': null,
        'usage': null,
      });
      expect(agent.contextFor(_session.path)!.percent, 5);
      expect(agent.plan!.fiveHours!.percent, 17);
    });

    test('does not start the sidecar', () async {
      await agent.loadUsage(_session);
      expect(sidecars, isEmpty);
    });

    test('is asked for again when Claude has finished', () async {
      await agent.send(_session, 'Hello');
      final sidecar = sidecars.single;
      expect(sidecar.sent, hasLength(1));
      sidecar.message(_result);
      await pumpEventQueue();
      expect(sidecar.sent.last, {...asked, 'cwd': _session.projectDir});
    });

    test('is asked for again when Claude Code broke or stopped', () async {
      await agent.send(_session, 'Hello');
      final sidecar = sidecars.single;
      sidecar.about('error', {'message': 'Boom'});
      await pumpEventQueue();
      expect(sidecar.sentOf('usage'), hasLength(1));
      sidecar.say({'type': 'usage', 'session': 'abc'});
      // Once for the two that say so.
      sidecar.about('closed');
      await pumpEventQueue();
      expect(sidecar.sentOf('usage'), hasLength(1));

      await agent.send(_session, 'Again');
      sidecar.about('closed');
      await pumpEventQueue();
      expect(sidecar.sentOf('usage'), hasLength(2));
    });

    test(
      'seeds a turn with known settings and updates on settings message',
      () async {
        await agent.start();
        final sidecar = sidecars.single;
        await agent.loadUsage(_session);
        sidecar.say({
          'type': 'usage',
          'session': 'abc',
          'context': context,
          'usage': limits,
          'settings': {
            'applied': {'model': 'claude-fable-5-2', 'effort': 'high'},
          },
        });
        expect(agent.settingsFor(_session.path)?.model, 'claude-fable-5-2');
        expect(agent.settingsFor(_session.path)?.effort, 'high');

        await agent.send(_session, 'Hello');
        final turn = agent.turnFor(_session.path)!;
        expect(turn.model, 'claude-fable-5-2');
        expect(turn.effort, 'high');

        sidecar.about('settings', {
          'settings': {
            'applied': {'model': 'claude-opus-5-5', 'effort': 'max'},
          },
        });
        expect(turn.model, 'claude-opus-5-5');
        expect(turn.effort, 'max');
        expect(agent.settingsFor(_session.path)?.model, 'claude-opus-5-5');
        expect(agent.settingsFor(_session.path)?.effort, 'max');
      },
    );
  });

  group('the Claude Code of a session', () {
    const init = {'type': 'system', 'subtype': 'init'};
    Map<String, dynamic> tasks(List<Map<String, Object?>> tasks) => {
      'type': 'system',
      'subtype': 'background_tasks_changed',
      'tasks': tasks,
    };

    test('shows what Claude says by itself when it has finished', () async {
      await agent.send(_session, 'Hello');
      final sidecar = sidecars.single;
      sidecar.message(_assistant('Started'));
      sidecar.message(_result);
      sidecar.message({'type': 'prompt_suggestion', 'suggestion': 'Go on'});
      expect(agent.busyIn(_session.path), isFalse);

      // What it left running is done, and it is told so.
      sidecar.message(init);
      expect(agent.busyIn(_session.path), isTrue);
      expect(agent.suggestionFor(_session.path), isNull);
      sidecar.message(_assistant('Saw it finish'));
      expect(replies(), ['Started', 'Saw it finish']);
      sidecar.message(_result);
      expect(agent.busyIn(_session.path), isFalse);
    });

    test('ends the turn when it stops by itself', () async {
      await agent.send(_session, 'Hello');
      sidecars.single.about('closed');
      expect(agent.busyIn(_session.path), isFalse);
      expect(replies(), ['Claude stopped without finishing its reply']);
    });

    test('is told to stop what Claude is doing', () async {
      agent.interrupt(_session.path);
      await agent.send(_session, 'Hello');
      final sidecar = sidecars.single;
      expect(sidecar.sentOf('interrupt'), isEmpty);

      agent.interrupt(_session.path);
      expect(sidecar.sent.last, {
        'type': 'interrupt',
        'session': 'abc',
        'code': 1,
      });
      sidecar.message({
        'type': 'result',
        'subtype': 'error_during_execution',
        'errors': ['[ede_diagnostic] result_type=user'],
      });
      // That is not something that went wrong.
      expect(agent.busyIn(_session.path), isFalse);
      expect(replies(), isEmpty);

      // Nor is its stopping before it had the prompt.
      await agent.send(_session, 'Again');
      agent.interrupt(_session.path);
      sidecar.about('closed');
      expect(agent.busyIn(_session.path), isFalse);
      expect(replies(), isEmpty);

      // Nothing is stopped when Claude is not at work.
      final sent = sidecar.sentOf('interrupt').length;
      agent.interrupt(_session.path);
      expect(sidecar.sentOf('interrupt'), hasLength(sent));
    });

    test('is told to stop what Claude has left running, with what it is '
        'doing', () async {
      await agent.send(_session, 'Hello');
      final sidecar = sidecars.single;
      sidecar.message(
        tasks([
          {
            'task_id': 'b1',
            'task_type': 'local_bash',
            'description': 'Build it',
          },
          {
            'task_id': 'a1',
            'task_type': 'local_agent',
            'description': 'Look around',
          },
          {'task_id': 'w1', 'task_type': 'monitor', 'ambient': true},
        ]),
      );
      final running = agent.backgroundTasksIn(_session.path);
      expect(
        [for (final task in running) (task.description, task.subagent)],
        [('Build it', false), ('Look around', true)],
      );

      agent.interrupt(_session.path);
      expect(sidecar.sent.skip(1), [
        {'type': 'interrupt', 'session': 'abc', 'code': 1},
        {'type': 'stopTask', 'session': 'abc', 'code': 1, 'task': 'b1'},
        {'type': 'stopTask', 'session': 'abc', 'code': 1, 'task': 'a1'},
      ]);

      // When Claude has finished, what it left running is stopped alone.
      sidecar.message(_result);
      await pumpEventQueue();
      expect(agent.canInterrupt(_session.path), isTrue);
      agent.interrupt(_session.path);
      expect(sidecar.sentOf('interrupt'), hasLength(1));
      expect(
        [for (final stop in sidecar.sentOf('stopTask')) stop['task']],
        ['b1', 'a1', 'b1', 'a1'],
      );
      sidecar.message(tasks([]));
      expect(agent.canInterrupt(_session.path), isFalse);
    });

    test('is stopped when the session has been left alone', () async {
      final agent = Agent(
        idle: const Duration(milliseconds: 40),
        start: ({required onMessage, required onExit}) async {
          sidecars.add(FakeSidecar(onMessage, onExit));
          return sidecars.last;
        },
      );
      addTearDown(agent.dispose);
      const wait = Duration(milliseconds: 100);
      await agent.send(_session, 'Hello');
      final sidecar = sidecars.single;
      // Not while Claude is at work.
      await Future<void>.delayed(wait);
      expect(sidecar.sentOf('close'), isEmpty);

      // Nor while something runs in the background.
      sidecar.message(
        tasks([
          {'task_id': 'b1', 'task_type': 'local_bash'},
        ]),
      );
      expect(agent.backgroundTasksIn(_session.path).single.id, 'b1');
      sidecar.message(_result);
      await Future<void>.delayed(wait);
      expect(sidecar.sentOf('close'), isEmpty);

      // Nor while the session is the one on the page. What only watches
      // is not work.
      agent.show(_session.path);
      sidecar.message(
        tasks([
          {'task_id': 'w1', 'task_type': 'monitor', 'ambient': true},
        ]),
      );
      expect(agent.backgroundTasksIn(_session.path), isEmpty);
      await Future<void>.delayed(wait);
      expect(sidecar.sentOf('close'), isEmpty);

      agent.show('/sessions/other.jsonl');
      expect(sidecar.sentOf('close'), isEmpty);
      await Future<void>.delayed(wait);
      expect(sidecar.sentOf('close'), [
        {'type': 'close', 'session': 'abc', 'code': 1},
      ]);
      // It has stopped, as it was told to, and is not told again.
      sidecar.about('closed');
      await Future<void>.delayed(wait);
      expect(sidecar.sentOf('close'), hasLength(1));
      expect(replies, isNotNull);
      expect(agent.turnFor(_session.path)!.replies, isEmpty);
    });
  });

  test('stops the sidecar when it is disposed of', () async {
    final agent = Agent(
      start: ({required onMessage, required onExit}) async {
        sidecars.add(FakeSidecar(onMessage, onExit));
        return sidecars.last;
      },
    );
    await agent.start();
    agent.dispose();
    expect(sidecars.single.killed, isTrue);
  });

  test('asks for the commands of a project once, and holds them', () async {
    final dir = _session.projectDir;
    expect(agent.commandsFor(dir), isEmpty);
    await agent.loadCommands(dir);
    await agent.loadCommands(dir);
    final sidecar = sidecars.single;
    expect(sidecar.sent, [
      {'type': 'commands', 'cwd': dir},
    ]);

    sidecar.say({
      'type': 'commands',
      'cwd': dir,
      'commands': [
        {'name': 'clear', 'description': 'Start afresh', 'argumentHint': ''},
      ],
    });
    expect(agent.commandsFor(dir).single.name, 'clear');
    expect(agent.commandsFor('/elsewhere'), isEmpty);
    expect(changes, 1);

    // Those of before are kept when they cannot be found out again.
    await agent.loadCommands(dir);
    expect(sidecar.sent, hasLength(2));
    sidecar.say({'type': 'commands', 'cwd': dir, 'commands': null});
    expect(agent.commandsFor(dir).single.name, 'clear');
  });

  test('starts a new session with the id that it was given', () async {
    await agent.send(_session, 'Hello', fresh: true);
    expect(sidecars.single.sent.last['session'], 'abc');
    expect(sidecars.single.sent.last['fresh'], isTrue);
  });

  group('a rewind', () {
    test('is sent with the prompt that goes on from it', () async {
      await agent.send(_session, 'Two, again', resumeAt: 's1');
      final sidecar = sidecars.single;
      expect(sidecar.sent.last['resumeAt'], 's1');
      sidecar.message(_result);
      await agent.send(_session, 'Three');
      expect(sidecar.sent.last.containsKey('resumeAt'), isFalse);
    });

    test('has the prompt that was sent last forgotten', () async {
      expect(agent.forget(_session.path), isTrue);
      await agent.send(_session, 'Two');
      final sidecar = sidecars.single;
      // Not while Claude is at work on it.
      expect(agent.forget(_session.path), isFalse);
      expect(agent.turnFor(_session.path), isNotNull);

      sidecar.message(_result);
      sidecar.message({'type': 'prompt_suggestion', 'suggestion': 'Go on'});
      var told = 0;
      agent.addListener(() => told++);
      expect(agent.forget(_session.path), isTrue);
      expect(agent.turnFor(_session.path), isNull);
      expect(agent.suggestionFor(_session.path), isNull);
      expect(told, 1);
      // Its Claude Code knows what was left behind, and is stopped.
      expect(sidecar.sent.last, {
        'type': 'close',
        'session': 'abc',
        'code': 1,
        'now': true,
      });
      // The next prompt is for another, and nothing that the one that was
      // stopped says is taken for its own: not its work, nor what it has
      // running, nor that it has stopped.
      await agent.send(_session, 'Two, again', resumeAt: 's1');
      expect(sidecar.sent.last['code'], 2);
      void stopped(String type, [Map<String, Object?> more = const {}]) =>
          sidecar.say({'type': type, 'session': 'abc', 'code': 1, ...more});
      stopped('message', {'message': _assistant('Of before')});
      stopped('message', {'message': _result});
      stopped('message', {
        'message': {
          'type': 'system',
          'subtype': 'background_tasks_changed',
          'tasks': [
            {'task_id': 'b1', 'task_type': 'local_bash'},
          ],
        },
      });
      stopped('error', {'message': 'Boom'});
      stopped('closed');
      expect(agent.busyIn(_session.path), isTrue);
      expect(agent.turnFor(_session.path)!.replies, isEmpty);
      expect(agent.backgroundTasksIn(_session.path), isEmpty);
      // What it asks is refused, as nobody is there to answer.
      stopped('ask', {'request': 7, 'tool': 'AskUserQuestion', 'input': {}});
      expect(agent.questionsFor(_session.path), isNull);
      expect(sidecar.sent.last['request'], 7);
      expect((sidecar.sent.last['result'] as Map)['behavior'], 'deny');

      // Its own are.
      sidecar.message(_assistant('Of now'));
      expect(replies(), ['Of now']);
      sidecar.about('closed');
      expect(agent.busyIn(_session.path), isFalse);
      // The one after it is another again.
      await agent.send(_session, 'Three');
      expect(sidecar.sent.last['code'], 3);
    });
  });
}
