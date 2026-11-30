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
    for (final entry in agent.turn!.replies) entry.text,
  ];

  test('sends a prompt and shows what comes back', () async {
    final sending = agent.send(_session, 'Hello');
    // The prompt is shown at once.
    expect(agent.turn!.prompt.text, 'Hello');
    expect(agent.busy, isTrue);
    await sending;

    expect(sidecars.single.sent, [
      {
        'type': 'send',
        'prompt': agent.turn!.id,
        'text': 'Hello',
        'cwd': _session.projectDir,
        'session': 'abc',
      },
    ]);
    sidecars.single.message(_assistant('Hi'));
    expect(replies(), ['Hi']);
    expect(agent.busy, isTrue);

    sidecars.single.message(_result);
    expect(agent.busy, isFalse);
    expect(agent.turn, isNotNull);
    sidecars.single.about('done');
    expect(replies(), ['Hi']);
  });

  test('sends the images of a prompt, and shows them', () async {
    final image = Uint8List.fromList([1, 2, 3]);
    await agent.send(_session, 'Look', images: [image]);
    expect(sidecars.single.sent.single['images'], [
      {'mediaType': 'image/png', 'data': 'AQID'},
    ]);
    expect(agent.turn!.prompt.images.single.bytes, image);

    sidecars.single.message(_result);
    await agent.send(_session, 'No image');
    expect(sidecars.single.sent.last.containsKey('images'), isFalse);
  });

  test('does not send while Claude is at work', () async {
    await agent.send(_session, 'One');
    await agent.send(_session, 'Two');
    expect(sidecars.single.sent, hasLength(1));
    expect(agent.turn!.prompt.text, 'One');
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

    final question = agent.questions!.questions.single;
    expect(question.text, 'Which colour?');
    expect(question.header, 'Colour');
    expect(question.multiSelect, isFalse);
    expect(question.options, [
      (label: 'Red', description: 'Warm'),
      (label: 'Blue', description: ''),
    ]);

    agent.answer({'Which colour?': 'Blue'});
    expect(agent.questions, isNull);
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
    agent.dismissQuestions();
    expect(agent.questions, isNull);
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
    expect(agent.questions, isNull);
    final reply = sidecars.single.sent.last;
    expect(reply['request'], 8);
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

      expect(agent.busy, isFalse);
      expect(agent.questions, isNull);
      expect(agent.problem, contains('exit code 1'));
      expect(agent.turn!.replies.single.kind, EntryKind.problem);

      await agent.send(_session, 'Again');
      expect(sidecars, hasLength(2));
      expect(agent.problem, isNull);
      expect(sidecars.last.sent.single['text'], 'Again');
      expect(agent.busy, isTrue);
    },
  );

  test('says why a sidecar could not start', () async {
    startFailure = 'Could not start node';
    await agent.send(_session, 'Hello');
    expect(agent.problem, 'Could not start node');
    expect(agent.busy, isFalse);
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
    expect(agent.busy, isFalse);
    expect(replies(), ['Boom']);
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
}
