import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tncode/theme.dart';
import 'package:tncode/working_indicator.dart';

void main() {
  testWidgets(
    'animates across two thirds of its box with inline model and effort',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme,
          home: const Scaffold(
            body: SizedBox(
              width: 600,
              child: WorkingIndicator(
                model: 'claude-opus-5-5',
                effort: 'medium',
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 5));
      expect(tester.hasRunningAnimations, isTrue);

      final wave = find.descendant(
        of: find.byType(WorkingIndicator),
        matching: find.byType(CustomPaint),
      );
      expect(wave, findsOneWidget);
      expect(tester.getSize(wave).width, closeTo(400, 0.01));
      expect(tester.getCenter(wave).dx, closeTo(300, 0.01));

      // The label is in the middle of the wave, on its line.
      final label = find.text('Opus 5.5  ·  medium');
      expect(label, findsOneWidget);
      final waveBox = tester.getRect(wave);
      final labelBox = tester.getRect(label);
      expect(labelBox.center.dx, closeTo(300, 0.01));
      expect(labelBox.center.dy, closeTo(waveBox.center.dy, 1.5));
      expect(labelBox.left, greaterThan(waveBox.left));
      expect(labelBox.right, lessThan(waveBox.right));

      // The wave is painted at each side of the label.
      await expectLater(
        wave,
        paints
          ..line()
          ..path()
          ..path()
          ..path()
          ..line()
          ..path()
          ..path()
          ..path(),
      );

      // Nothing is left running when it is taken away.
      await tester.pumpWidget(
        MaterialApp(theme: appTheme, home: const Scaffold()),
      );
      expect(tester.hasRunningAnimations, isFalse);
    },
  );

  testWidgets('handles missing effort or missing model gracefully', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: const Scaffold(
          body: SizedBox(
            width: 600,
            child: WorkingIndicator(model: 'claude-fable-5-2'),
          ),
        ),
      ),
    );
    expect(find.text('Fable 5.2'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: const Scaffold(
          body: SizedBox(width: 600, child: WorkingIndicator()),
        ),
      ),
    );
    expect(find.byType(Text), findsNothing);
    final wave = find.descendant(
      of: find.byType(WorkingIndicator),
      matching: find.byType(CustomPaint),
    );
    expect(wave, findsOneWidget);
    expect(tester.getSize(wave).width, closeTo(400, 0.01));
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
