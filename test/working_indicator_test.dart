import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tncode/theme.dart';
import 'package:tncode/working_indicator.dart';

void main() {
  Widget app([Widget? indicator]) => MaterialApp(
    theme: appTheme,
    home: Scaffold(body: SizedBox(width: 600, child: indicator)),
  );

  final puzzle = find.descendant(
    of: find.byType(WorkingIndicator),
    matching: find.byType(CustomPaint),
  );

  testWidgets('shows a puzzle that moves between the model and the effort', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(const WorkingIndicator(model: 'claude-opus-5-5', effort: 'medium')),
    );
    await tester.pump(const Duration(seconds: 5));
    expect(tester.hasRunningAnimations, isTrue);

    // The puzzle is in the middle, with its eight tiles.
    expect(tester.getCenter(puzzle).dx, closeTo(300, 0.01));
    expect(
      tester.getSize(puzzle),
      const Size.square(WorkingIndicator.puzzleSize),
    );
    var tiles = paints;
    for (var i = 0; i < 8; i++) {
      tiles = tiles..rrect();
    }
    expect(puzzle, tiles);

    // The model is against its left and the effort against its right, on
    // its line.
    final box = tester.getRect(puzzle);
    final model = tester.getRect(find.text('Opus 5.5'));
    final effort = tester.getRect(find.text('medium'));
    expect(box.left - model.right, closeTo(11, 0.01));
    expect(effort.left - box.right, closeTo(11, 0.01));
    expect(model.center.dy, closeTo(box.center.dy, 1.5));
    expect(effort.center.dy, closeTo(box.center.dy, 1.5));

    // Nothing is left running when it is taken away.
    await tester.pumpWidget(app());
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('handles missing effort or missing model gracefully', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(const WorkingIndicator(model: 'claude-fable-5-2')),
    );
    expect(find.text('Fable 5.2'), findsOneWidget);
    expect(tester.getCenter(puzzle).dx, closeTo(300, 0.01));

    await tester.pumpWidget(app(const WorkingIndicator(effort: 'high')));
    expect(find.text('high'), findsOneWidget);
    expect(tester.getCenter(puzzle).dx, closeTo(300, 0.01));

    await tester.pumpWidget(app(const WorkingIndicator()));
    expect(find.byType(Text), findsNothing);
    expect(tester.getCenter(puzzle).dx, closeTo(300, 0.01));
  });

  test('formats Claude model ids cleanly', () {
    expect(formatModelName('claude-opus-5-5'), 'Opus 5.5');
    expect(formatModelName('claude-fable-5-2'), 'Fable 5.2');
    expect(formatModelName('claude-sonnet-4-5-20250929'), 'Sonnet 4.5');
    expect(formatModelName('claude-opus-4-6[1m]'), 'Opus 4.6 (1M)');
    expect(formatModelName('claude-3-7-sonnet-20250219'), 'Sonnet 3.7');
    expect(
      formatModelName('us.anthropic.claude-sonnet-4-5-20250929-v1:0'),
      'Sonnet 4.5',
    );
    expect(formatModelName('opus'), 'Opus');
    expect(formatModelName('custom-model'), 'custom-model');
  });
}
