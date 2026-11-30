import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tncode/agent.dart';
import 'package:tncode/command_menu.dart';
import 'package:tncode/composer.dart';
import 'package:tncode/question_panel.dart';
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

  /// Shows the box.
  Future<void> open(WidgetTester tester) async {
    agent = Agent(
      start: ({required onMessage, required onExit}) async =>
          sidecar = FakeSidecar(onMessage, onExit),
    );
    addTearDown(agent.dispose);
    sent = [];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const Spacer(),
              Composer(
                agent: agent,
                session: '/sessions/abc.jsonl',
                projectDir: dir,
                canSend: true,
                onSend: (text, images) {
                  sent.add(text);
                  sentImages = images;
                },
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
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byType(QuestionPanel), findsNothing);

    // The other session is still at work.
    await ask(session('abc'));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.byType(QuestionPanel), findsOneWidget);
    // The times under the box count up until the turn is over.
    sidecar.about('done');
    await tester.pump(const Duration(milliseconds: 200));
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
}
