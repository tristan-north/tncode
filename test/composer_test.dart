import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tncode/agent.dart';
import 'package:tncode/command_menu.dart';
import 'package:tncode/composer.dart';
import 'package:tncode/question_panel.dart';
import 'package:tncode/rewind.dart';
import 'package:tncode/rewind_panel.dart';
import 'package:tncode/sessions.dart';

import 'agent_test.dart' show FakeSidecar;

/// A PNG of one pixel.
final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/'
  'iZk9HQAAAABJRU5ErkJggg==',
);

void main() {
  final dir = Directory.systemTemp.path;
  late Agent agent;
  late FakeSidecar sidecar;
  late List<String> sent;
  late List<Uint8List> sentImages;
  late _FakeRewinder rewinder;
  late Map<String?, bool> typed;

  /// Shows the box.
  Future<void> open(
    WidgetTester tester, {
    Widget above = const Spacer(),
    String session = '/sessions/abc.jsonl',
    bool again = false,
  }) async {
    if (!again) {
      rewinder = _FakeRewinder();
      agent = Agent(
        start: ({required onMessage, required onExit}) async =>
            sidecar = FakeSidecar(onMessage, onExit),
      );
      addTearDown(agent.dispose);
      sent = [];
      typed = {};
    }
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              above,
              Composer(
                agent: agent,
                session: session,
                projectDir: dir,
                canSend: true,
                onSend: (text, images) {
                  sent.add(text);
                  sentImages = images;
                },
                rewinder: rewinder,
                onTyped: (session, isTyped) => typed[session] = isTyped,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// Shows the box, types [text] in it and says what the commands are.
  Future<void> type(WidgetTester tester, String text) async {
    await open(tester);
    await tester.enterText(find.byType(TextField), text);
    await tester.pump();
    expect(sidecar.sent, [
      {'type': 'commands', 'cwd': dir},
    ]);
    sidecar.say({
      'type': 'commands',
      'cwd': dir,
      'commands': [
        {'name': 'clear', 'description': 'Start afresh', 'argumentHint': ''},
        {'name': 'compact', 'description': 'Make short', 'argumentHint': ''},
        {'name': 'review', 'description': 'Review', 'argumentHint': '<pr>'},
      ],
    });
    await tester.pump();
  }

  String text(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  testWidgets('offers the commands that a slash begins', (tester) async {
    await type(tester, '/c');
    expect(find.text('Start afresh'), findsOneWidget);
    expect(find.text('Make short'), findsOneWidget);
    expect(find.text('Review'), findsNothing);

    await tester.enterText(find.byType(TextField), '/c and more');
    await tester.pump();
    expect(find.byType(CommandMenu), findsNothing);
  });

  testWidgets('the arrows pick a command and Tab completes it', (tester) async {
    await type(tester, '/c');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(text(tester), '/compact ');
    expect(find.byType(CommandMenu), findsNothing);
    expect(sent, isEmpty);
  });

  testWidgets('Enter completes a command, and then sends it', (tester) async {
    await type(tester, '/cl');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(text(tester), '/clear ');
    expect(sent, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(sent, ['/clear']);
  });

  testWidgets('Enter sends a command that is typed in full', (tester) async {
    await type(tester, '/clear');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(sent, ['/clear']);
  });

  testWidgets('a click completes a command', (tester) async {
    await type(tester, '/');
    await tester.tap(find.text('Review'));
    await tester.pump();
    expect(text(tester), '/review ');
  });

  testWidgets('Escape closes the menu until a command is begun again', (
    tester,
  ) async {
    await type(tester, '/c');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byType(CommandMenu), findsNothing);
    await tester.enterText(find.byType(TextField), '/cl');
    await tester.pump();
    expect(find.byType(CommandMenu), findsNothing);

    await tester.enterText(find.byType(TextField), '');
    await tester.enterText(find.byType(TextField), '/cl');
    await tester.pump();
    expect(find.byType(CommandMenu), findsOneWidget);
  });

  testWidgets('shows that Claude is at work, and what it asks, only in the '
      'session of the prompt', (tester) async {
    await open(tester);
    SessionInfo session(String id) => SessionInfo(
      id: id,
      path: '/sessions/$id.jsonl',
      title: 'A session',
      projectDir: dir,
      lastActivity: DateTime(2026),
    );
    Future<void> ask(SessionInfo session) async {
      await agent.send(session, 'Hello');
      sidecar.about('ask', {
        'request': 1,
        'tool': 'AskUserQuestion',
        'input': {
          'questions': [
            {
              'question': 'Which one?',
              'header': 'Pick',
              'options': [
                {'label': 'This', 'description': ''},
                {'label': 'That', 'description': ''},
              ],
              'multiSelect': false,
            },
          ],
        },
      });
      await tester.pump();
    }

    await ask(session('other'));
    expect(agent.questionsFor('/sessions/other.jsonl'), isNotNull);
    expect(find.byType(QuestionPanel), findsNothing);

    // The other session is still at work.
    await ask(session('abc'));
    expect(find.byType(QuestionPanel), findsOneWidget);
    // The wait under the box is counted until the turn is over.
    sidecar.message({'type': 'result', 'subtype': 'success'});
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets('the button beside the box stops Claude while it is at work, and '
      'Escape does not', (tester) async {
    await open(tester);
    final session = SessionInfo(
      id: 'abc',
      path: '/sessions/abc.jsonl',
      title: 'A session',
      projectDir: dir,
      lastActivity: DateTime(2026),
    );
    expect(find.text('Interrupt'), findsNothing);
    await agent.send(session, 'Hello');
    await tester.pump();
    List<Map<String, Object?>> stops() => sidecar.sentOf('interrupt');

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(stops(), isEmpty);

    await tester.tap(find.text('Interrupt'));
    expect(stops(), [
      {'type': 'interrupt', 'session': 'abc', 'code': 1},
    ]);

    // What Claude has left running is said over the box, and is stopped
    // with it, or by itself when Claude has finished.
    sidecar.message({
      'type': 'system',
      'subtype': 'background_tasks_changed',
      'tasks': [
        {'task_id': 'b1', 'task_type': 'local_bash', 'description': 'Build'},
      ],
    });
    await tester.pump();
    expect(find.textContaining('Build'), findsOneWidget);
    sidecar.message({'type': 'result', 'subtype': 'error_during_execution'});
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('Interrupt'));
    expect(sidecar.sentOf('stopTask'), [
      {'type': 'stopTask', 'session': 'abc', 'code': 1, 'task': 'b1'},
    ]);

    sidecar.message({
      'type': 'system',
      'subtype': 'background_tasks_changed',
      'tasks': <Object>[],
    });
    await tester.pump();
    expect(find.textContaining('Build'), findsNothing);
    expect(find.text('Interrupt'), findsNothing);
  });

  group('pasting', () {
    /// Shows the box, with [text] and [image] on the clipboard.
    Future<void> show(
      WidgetTester tester, {
      String? text,
      Uint8List? image,
    }) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        return call.method == 'Clipboard.getData' && text != null
            ? {'text': text}
            : null;
      });
      messenger.setMockMethodCallHandler(
        Composer.clipboard,
        (call) async => image,
      );
      addTearDown(() {
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        messenger.setMockMethodCallHandler(Composer.clipboard, null);
      });
      await open(tester);
    }

    Future<void> paste(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
      await tester.pumpAndSettle();
    }

    testWidgets('what is in the box stays with its session', (tester) async {
      await show(tester, image: png);
      await tester.enterText(find.byType(TextField), 'For the first');
      await paste(tester);
      expect(find.byType(Image), findsOneWidget);

      await open(tester, session: '/sessions/def.jsonl', again: true);
      expect(text(tester), '');
      expect(find.byType(Image), findsNothing);
      await tester.enterText(find.byType(TextField), 'For the second');

      await open(tester, again: true);
      expect(text(tester), 'For the first');
      expect(find.byType(Image), findsOneWidget);

      await open(tester, session: '/sessions/def.jsonl', again: true);
      expect(text(tester), 'For the second');
      expect(find.byType(Image), findsNothing);
      expect(typed, {'/sessions/abc.jsonl': true, '/sessions/def.jsonl': true});

      await tester.enterText(find.byType(TextField), '');
      expect(typed['/sessions/def.jsonl'], isFalse);
      // An image by itself is something in the box.
      await open(tester, again: true);
      await tester.enterText(find.byType(TextField), '');
      expect(typed['/sessions/abc.jsonl'], isTrue);
      await tester.tap(find.byTooltip('Remove the image'));
      await tester.pump();
      expect(typed['/sessions/abc.jsonl'], isFalse);
    });

    testWidgets('an image is attached, and sent by itself', (tester) async {
      await show(tester, image: png);
      await paste(tester);
      expect(find.byType(Image), findsOneWidget);
      expect(text(tester), '');

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(sent, ['']);
      expect(sentImages, [png]);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('images are sent with what is typed', (tester) async {
      await show(tester, image: png);
      await paste(tester);
      await paste(tester);
      await tester.enterText(find.byType(TextField), 'What is this?');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(sent, ['What is this?']);
      expect(sentImages, [png, png]);
    });

    testWidgets('text is put in the box, where the selection is', (
      tester,
    ) async {
      await show(tester, text: 'new', image: png);
      await tester.enterText(find.byType(TextField), 'an old word');
      tester.widget<TextField>(find.byType(TextField)).controller!.selection =
          const TextSelection(baseOffset: 3, extentOffset: 6);
      await paste(tester);
      expect(text(tester), 'an new word');
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('an image is taken off by its button, or by Backspace', (
      tester,
    ) async {
      await show(tester, image: png);
      await paste(tester);
      await paste(tester);
      await tester.tap(find.byTooltip('Remove the image').first);
      await tester.pump();
      expect(find.byType(Image), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();
      expect(find.byType(Image), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(sent, isEmpty);
    });

    testWidgets('nothing happens when the clipboard holds neither', (
      tester,
    ) async {
      await show(tester);
      await paste(tester);
      expect(find.byType(Image), findsNothing);
      expect(text(tester), '');
    });
  });

  group('/rewind', () {
    Future<void> rewind(WidgetTester tester) async {
      await open(tester);
      await tester.enterText(find.byType(TextField), '/rewind');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
    }

    testWidgets('is offered, and is not sent to Claude', (tester) async {
      await type(tester, '/re');
      expect(find.text('/rewind'), findsOneWidget);
      expect(find.text('Review'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '/rewind');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      expect(find.byType(RewindPanel), findsOneWidget);
      expect(find.text('Second prompt'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(RewindPanel), findsNothing);
      expect(text(tester), '');
    });

    testWidgets('rewinds to before the prompt that is picked', (tester) async {
      await rewind(tester);
      // The latest prompt is picked: go to the one before.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(rewinder.done, ['u1']);
      expect(find.byType(RewindPanel), findsNothing);
      // The prompt is in the box, to be sent again.
      expect(text(tester), 'First prompt');
      expect(sent, isEmpty);
    });

    testWidgets('is picked in with J and K too', (tester) async {
      await rewind(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(rewinder.done, ['u1']);
    });

    testWidgets('says why it could not be done', (tester) async {
      await rewind(tester);
      rewinder.problem = 'Claude is at work';
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('Claude is at work'), findsOneWidget);
      expect(find.byType(RewindPanel), findsOneWidget);
      expect(rewinder.done, isEmpty);
    });
  });

  group('what is typed when the box does not have the keyboard', () {
    bool focused(WidgetTester tester) =>
        tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus;

    testWidgets('goes to the box, which takes the keyboard', (tester) async {
      await open(tester);
      await tester.enterText(find.byType(TextField), 'So');
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pump();
      expect(focused(tester), isFalse);

      // What is typed after it comes as any text in the box does.
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF, character: 'f');
      await tester.pump();
      expect(text(tester), 'Sof');
      expect(focused(tester), isTrue);
    });

    testWidgets('is left alone when it is a key that types nothing, or one '
        'with Control', (tester) async {
      await open(tester);
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter, character: '\n');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF, character: 'f');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(text(tester), '');
      expect(focused(tester), isFalse);
    });

    /// Shows the box, with something suggested, and without the keyboard.
    Future<void> suggest(WidgetTester tester) async {
      await open(tester);
      await agent.send(
        SessionInfo(
          id: 'abc',
          path: '/sessions/abc.jsonl',
          title: 'A session',
          projectDir: dir,
          lastActivity: DateTime(2026),
        ),
        'Hello',
      );
      sidecar.message({'type': 'result', 'subtype': 'success'});
      sidecar.message({'type': 'prompt_suggestion', 'suggestion': 'Go on'});
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pump();
      expect(focused(tester), isFalse);
    }

    testWidgets('takes the suggestion when it is the right arrow', (
      tester,
    ) async {
      await suggest(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(text(tester), 'Go on');
      expect(focused(tester), isTrue);
    });

    testWidgets('does not take the suggestion when the box holds something', (
      tester,
    ) async {
      await suggest(tester);
      await tester.enterText(find.byType(TextField), 'So');
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(text(tester), 'So');
    });

    testWidgets('stays in another box that it is typed in', (tester) async {
      final other = FocusNode();
      addTearDown(other.dispose);
      final otherField = TextEditingController();
      addTearDown(otherField.dispose);
      await open(
        tester,
        above: Expanded(
          child: EditableText(
            controller: otherField,
            focusNode: other,
            style: const TextStyle(),
            cursorColor: Colors.black,
            backgroundCursorColor: Colors.black,
          ),
        ),
      );
      other.requestFocus();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.keyF, character: 'f');
      await tester.pump();
      expect(text(tester), '');
      expect(other.hasFocus, isTrue);
    });
  });

  group('Escape pressed twice', () {
    testWidgets('empties the box', (tester) async {
      await open(tester);
      await tester.enterText(find.byType(TextField), 'Not this');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(text(tester), 'Not this');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(text(tester), '');
      expect(find.byType(RewindPanel), findsNothing);
    });

    testWidgets('in an empty box opens the panel of /rewind', (tester) async {
      await open(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byType(RewindPanel), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(RewindPanel), findsOneWidget);
    });

    testWidgets('does nothing when the two are far apart', (tester) async {
      await open(tester);
      await tester.enterText(find.byType(TextField), 'Keep this');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 900)),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(text(tester), 'Keep this');
    });

    testWidgets('closes the menu of commands with the first', (tester) async {
      await type(tester, '/c');
      expect(find.byType(CommandMenu), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byType(CommandMenu), findsNothing);
      expect(text(tester), '/c');
    });
  });
}

class _FakeRewinder implements Rewinder {
  /// The prompts that were rewound to.
  final done = <String>[];
  String? problem;

  @override
  Future<List<RewindPoint>> rewindPoints() async => [
    RewindPoint(
      id: 'u1',
      parent: 'p0',
      text: 'First prompt',
      time: DateTime(2026),
    ),
    RewindPoint(
      id: 'u2',
      parent: 'p1',
      text: 'Second prompt',
      time: DateTime(2026),
    ),
  ];

  @override
  String? rewind(RewindPoint point) {
    if (problem != null) return problem;
    done.add(point.id);
    return null;
  }
}
