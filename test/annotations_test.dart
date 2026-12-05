import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tncode/annotation_highlights.dart';
import 'package:tncode/annotation_layer.dart';
import 'package:tncode/annotations.dart';
import 'package:tncode/markdown.dart';

const _reply = '''
First paragraph with **bold** and `code` in it.

- item one
- item two

```
some code
```

Last paragraph.
''';

void main() {
  late Annotations board;
  late ScrollController scroll;

  /// The text selected on the page.
  String? selected;

  /// The mouse that the helpers below click with.
  TestGesture? mouse;

  Future<void> pumpPage(WidgetTester tester) async {
    board = Annotations();
    scroll = ScrollController();
    selected = null;
    mouse = null;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AnnotationLayer(
            board: board,
            scroll: scroll,
            child: SelectionArea(
              onSelectionChanged: (content) => selected = content?.plainText,
              child: ListView(
                controller: scroll,
                children: [
                  const Text('A prompt, which cannot be annotated.'),
                  Annotatable(
                    name: ('session', '1'),
                    board: board,
                    child: const MarkdownText(_reply),
                  ),
                  Annotatable(
                    name: ('session', '2'),
                    board: board,
                    child: const MarkdownText('A second reply.'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Selects with the mouse from the start of the text [from] to the end of
  /// the text [to].
  Future<void> select(WidgetTester tester, String from, String to) async {
    final start = tester.getRect(find.textContaining(from, findRichText: true));
    final end = tester.getRect(find.textContaining(to, findRichText: true));
    final gesture = await tester.startGesture(
      start.centerLeft + const Offset(1, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(end.center);
    await tester.pump();
    await gesture.moveTo(end.centerRight - const Offset(1, 0));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
  }

  /// Moves the mouse of the test to [position].
  Future<TestGesture> moveTo(WidgetTester tester, Offset position) async {
    var gesture = mouse;
    if (gesture == null) {
      gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      mouse = gesture;
      await gesture.addPointer(location: position);
    } else {
      await gesture.moveTo(position);
    }
    return gesture;
  }

  Future<void> click(WidgetTester tester, Offset position) async {
    final gesture = await moveTo(tester, position);
    await gesture.down(position);
    await gesture.up();
    await tester.pumpAndSettle();
  }

  /// Annotates, with Shift held, from the first word of the text [from] to
  /// the last word of the text [to].
  Future<void> pick(WidgetTester tester, String from, String to) async {
    final start = tester.getRect(find.textContaining(from, findRichText: true));
    final end = tester.getRect(find.textContaining(to, findRichText: true));
    final a = start.centerLeft + const Offset(8, 0);
    final b = end.centerRight - const Offset(8, 0);
    await moveTo(tester, a);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    await click(tester, a);
    await click(tester, b);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
  }

  Future<void> clickAway(WidgetTester tester) async {
    await click(tester, const Offset(700, 590));
  }

  testWidgets('picked words are annotated by typing and clicking away', (
    tester,
  ) async {
    await pumpPage(tester);
    await pick(tester, 'First paragraph', 'item two');
    expect(find.byType(TextField), findsOneWidget);

    tester.testTextInput.enterText('Too long.');
    await clickAway(tester);
    expect(find.byType(TextField), findsNothing);
    expect(board.count, 1);
    expect(
      board.export(('session', '1')),
      '> First paragraph with bold and code in it.\n'
      '> • item one\n'
      '> • item two\n'
      'Too long.',
    );
  });

  testWidgets('clicking away with nothing typed drops the annotation', (
    tester,
  ) async {
    await pumpPage(tester);
    await pick(tester, 'Last paragraph', 'Last paragraph');
    expect(find.byType(TextField), findsOneWidget);
    await clickAway(tester);
    expect(find.byType(TextField), findsNothing);
    expect(board.count, 0);
  });

  testWidgets('text outside a reply is not annotated', (tester) async {
    await pumpPage(tester);
    await pick(tester, 'A prompt', 'A prompt');
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('annotations are copied by reply, and one can be reopened', (
    tester,
  ) async {
    await pumpPage(tester);
    await pick(tester, 'A second reply', 'A second reply');
    tester.testTextInput.enterText('Second.');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    await pick(tester, 'some code', 'some code');
    tester.testTextInput.enterText('First.');
    await clickAway(tester);
    await pick(tester, 'First paragraph', 'First paragraph');
    tester.testTextInput.enterText('Earlier.');
    await clickAway(tester);
    // Each reply's annotations are copied apart, in the order of their text.
    expect(
      board.export(('session', '1')),
      '> First paragraph with bold and code in it.\nEarlier.\n\n'
      '> some code\nFirst.',
    );
    expect(board.export(('session', '2')), '> A second reply.\nSecond.');

    // A click on a highlight opens its annotation; emptying it deletes it.
    await click(
      tester,
      tester.getCenter(find.textContaining('some code', findRichText: true)),
    );
    expect(find.text('First.'), findsOneWidget);
    await tester.tap(find.byTooltip('Delete this annotation'));
    await tester.pumpAndSettle();
    expect(board.countIn(('session', '1')), 1);
    expect(board.count, 2);
  });

  /// The middle of the first word of the text [text].
  Offset word(WidgetTester tester, String text) =>
      tester.getRect(find.textContaining(text, findRichText: true)).centerLeft +
      const Offset(8, 0);

  testWidgets('with Shift held, two clicks annotate the words between them', (
    tester,
  ) async {
    await pumpPage(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: word(tester, 'item one'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    await mouse.down(word(tester, 'item one'));
    await mouse.up();
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);

    // The second word can be the earlier one.
    await mouse.moveTo(word(tester, 'First paragraph'));
    await mouse.down(word(tester, 'First paragraph'));
    await mouse.up();
    await tester.pumpAndSettle();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(find.byType(TextField), findsOneWidget);
    tester.testTextInput.enterText('Picked.');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      board.export(('session', '1')),
      '> First paragraph with bold and code in it.\n> • item\nPicked.',
    );
  });

  testWidgets('the second click can be past the end of a line or below', (
    tester,
  ) async {
    await pumpPage(tester);
    final first = tester.getRect(
      find.textContaining('First paragraph', findRichText: true),
    );
    await moveTo(tester, word(tester, 'item one'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    await click(tester, word(tester, 'item one'));
    await click(tester, Offset(790, first.center.dy));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    tester.testTextInput.enterText('To the end of the line.');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      board.export(('session', '1')),
      '> it.\n> • item\nTo the end of the line.',
    );

    // Below the reply, which is over the reply after it.
    await moveTo(tester, word(tester, 'some code'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    await click(tester, word(tester, 'some code'));
    await click(tester, word(tester, 'A second reply'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    tester.testTextInput.enterText('To the end.');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(board.countIn(('session', '1')), 2);
    expect(
      board.export(('session', '1')),
      contains('> some code\n> Last paragraph.\nTo the end.'),
    );
  });

  testWidgets('letting go of Shift forgets the first word', (tester) async {
    await pumpPage(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: word(tester, 'item one'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await mouse.down(word(tester, 'item one'));
    await mouse.up();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await mouse.moveTo(word(tester, 'Last paragraph'));
    await mouse.down(word(tester, 'Last paragraph'));
    await mouse.up();
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);

    await mouse.moveTo(word(tester, 'some code'));
    await mouse.down(word(tester, 'some code'));
    await mouse.up();
    await tester.pumpAndSettle();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    tester.testTextInput.enterText('Both.');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(board.export(('session', '1')), '> some code\n> Last\nBoth.');
  });

  testWidgets('dragging selects text and annotates nothing', (tester) async {
    await pumpPage(tester);
    await select(tester, 'Last paragraph', 'Last paragraph');
    expect(find.byType(TextField), findsNothing);
    expect(board.count, 0);
    expect(selected, 'Last paragraph.');
  });

  testWidgets('clearing annotations closes an open comment box', (
    tester,
  ) async {
    await pumpPage(tester);
    await pick(tester, 'Last paragraph', 'Last paragraph');
    expect(find.byType(TextField), findsOneWidget);

    board.clearSession('session');
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(board.count, 0);
    expect(board.open, isNull);
  });

  test('clearing a session leaves the annotations of the others', () {
    final board = Annotations();
    for (final session in ['one', 'two']) {
      board.add(Mark((session, '1'), 0, 4, 'word'));
      board.closeOpen(save: true, comment: 'About $session');
    }

    board.clearSession('one');
    expect(board.countInSession('one'), 0);
    expect(board.countInSession('two'), 1);
    expect(board.export(('two', '1')), '> word\nAbout two');
  });
}
