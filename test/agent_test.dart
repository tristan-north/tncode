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

  /// Says something of the given type about the prompt that was sent last.
  void about(String type, [Map<String, Object?> more = const {}]) =>
      say({'type': type, 'prompt': prompt, ...more});

  /// Says a message of the SDK for the prompt that was sent last.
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
      },
    ]);
    sidecars.single.message(_assistant('Hi'));
    expect(replies(), ['Hi']);
    expect(agent.busyIn(_session.path), isTrue);

    sidecars.single.message(_result);
    expect(agent.busyIn(_session.path), isFalse);
    expect(agent.turnFor(_session.path), isNotNull);
    sidecars.single.about('done');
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
    final one = sidecar.prompt;
    await agent.send(other, 'Two');
    final two = sidecar.prompt;
    expect(sidecar.sent.map((m) => m['session']), ['abc', 'def']);

    Map<String, Object?> ask(int request, String question) => {
      'request': request,
      'tool': 'AskUserQuestion',
      'input': {
        'questions': [
          {'question': question},
        ],
      },
    };
    void say(Object? prompt, String type, Map<String, Object?> more) =>
        sidecar.say({'type': type, 'prompt': prompt, ...more});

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
      final first = sidecar.prompt;
      sidecar.message(_result);
      sidecar.message({'type': 'prompt_suggestion', 'suggestion': ' Go on '});

      expect(agent.suggestionFor(_session.path), 'Go on');
      expect(agent.suggestionFor('/sessions/other.jsonl'), isNull);

      await agent.send(_session, 'Go on');
      expect(agent.suggestionFor(_session.path), isNull);
      // One that comes late, for the turn before, is not shown.
      sidecar.say({
        'type': 'message',
        'prompt': first,
        'message': {'type': 'prompt_suggestion', 'suggestion': 'Stale'},
      });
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
      sidecar.message(_result);
      expect(sidecar.sent, hasLength(1));
      sidecar.about('done');
      await pumpEventQueue();
      expect(sidecar.sent.last, {...asked, 'cwd': _session.projectDir});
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

  group('a rewind', () {
    final point = RewindPoint(
      id: 'u2',
      parent: 's1',
      text: 'Two',
      time: DateTime(2026, 1, 1, 12),
    );

    test('of the conversation is sent with the next prompt', () async {
      await agent.send(_session, 'Two');
      final sidecar = sidecars.single;
      sidecar.message({'type': 'system', 'subtype': 'init'});
      sidecar.message(_result);
      sidecar.about('done');

      expect(agent.rewindConversation(_session, point), isTrue);
      // The prompts from that one until now are left behind, the turn that
      // was sent from here among them.
      expect(agent.turnFor(_session.path), isNull);
      expect(agent.leftBehind(_session.path, point.time), isTrue);
      expect(
        agent.leftBehind(_session.path, DateTime(2026, 1, 1, 11)),
        isFalse,
      );
      expect(
        agent.leftBehind(
          _session.path,
          DateTime.now().add(const Duration(seconds: 1)),
        ),
        isFalse,
      );
      expect(agent.leftBehind('/sessions/other.jsonl', point.time), isFalse);

      await agent.send(_session, 'Two, again');
      expect(sidecar.sent.last['resumeAt'], 's1');
      // Until Claude Code has started there, a prompt goes on from there.
      sidecar.about('error', {'message': 'Could not start'});
      await agent.send(_session, 'Two, once more');
      expect(sidecar.sent.last['resumeAt'], 's1');
      sidecar.message({'type': 'system', 'subtype': 'init'});
      sidecar.message(_result);
      sidecar.about('done');
      await agent.send(_session, 'Three');
      expect(sidecar.sent.last.containsKey('resumeAt'), isFalse);
    });

    test('is not made while Claude is at work, or to before nothing', () async {
      final first = RewindPoint(
        id: 'u1',
        parent: null,
        text: 'One',
        time: point.time,
      );
      expect(agent.rewindConversation(_session, first), isFalse);
      await agent.send(_session, 'Hello');
      expect(agent.rewindConversation(_session, point), isFalse);
      expect(agent.leftBehind(_session.path, point.time), isFalse);
    });
  });
}
