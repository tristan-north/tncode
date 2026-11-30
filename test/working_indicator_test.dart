import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tncode/theme.dart';
import 'package:tncode/working_indicator.dart';

void main() {
  testWidgets('the lights go on for as long as they are shown', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: const Scaffold(body: WorkingIndicator()),
      ),
    );
    await tester.pump(const Duration(seconds: 5));
    expect(tester.hasRunningAnimations, isTrue);
    await expectLater(find.byType(WorkingIndicator), paints..circle());

    // Nothing is left running when they are taken away.
    await tester.pumpWidget(
      MaterialApp(theme: appTheme, home: const Scaffold()),
    );
    expect(tester.hasRunningAnimations, isFalse);
  });
}
