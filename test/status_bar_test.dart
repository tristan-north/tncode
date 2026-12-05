import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tncode/git.dart';
import 'package:tncode/status_bar.dart';
import 'package:tncode/usage.dart';

/// Stands in for git: has the branches that the test gives it, and will not
/// check out the one called `locked`.
class FakeCheckout extends Fake with ChangeNotifier implements Checkout {
  FakeCheckout(this.dir);

  @override
  final String dir;

  @override
  String? name = 'main';

  @override
  bool detached = false;

  @override
  int? changed;

  @override
  bool unwatched = false;

  /// As when files are written or committed.
  void count(int? files) {
    changed = files;
    notifyListeners();
  }

  @override
  Future<List<String>> branches() async => ['locked', 'main', 'other'];

  @override
  Future<String?> switchTo(String branch) async {
    if (branch == 'locked') return 'error: file.txt would be overwritten';
    checkOut(branch);
    return null;
  }

  /// As when the branch is changed elsewhere.
  void checkOut(String branch) {
    name = branch;
    notifyListeners();
  }
}

void main() {
  late FakeCheckout branch;
  var refreshes = 0;

  Future<void> show(
    WidgetTester tester, {
    String? projectDir = '/project',
    ContextUsage? contextUsage,
    PlanUsage? plan,
  }) async {
    refreshes = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const Spacer(),
              StatusBar(
                projectDir: projectDir,
                contextUsage: contextUsage,
                plan: plan,
                onRefresh: () => refreshes++,
                openCheckout: (dir) => branch = FakeCheckout(dir),
              ),
            ],
          ),
        ),
      ),
    );
  }

  const plan = PlanUsage(
    fiveHours: LimitUsage(percent: 17),
    week: LimitUsage(percent: 12),
    models: [LimitUsage(percent: 23, name: 'Fable')],
  );

  /// What the bar says of how much is used: the context as it is written,
  /// and each limit as its name and how far its bar is filled.
  List<String> used(WidgetTester tester) {
    final bars = tester
        .widgetList<LinearProgressIndicator>(
          find.byType(LinearProgressIndicator),
        )
        .toList();
    final names = [
      for (final text in tester.widgetList<Text>(find.byType(Text)))
        if (const ['5h', 'Week', 'Weekly Fable'].contains(text.data))
          text.data!,
    ];
    return [
      for (final text in tester.widgetList<Text>(find.byType(Text)))
        ?text.textSpan?.toPlainText(),
      for (final (i, name) in names.indexed) '$name ${bars[i].value}',
    ];
  }

  testWidgets('shows the branch, and follows it', (tester) async {
    await show(tester);
    expect(branch.dir, '/project');
    expect(find.text('main'), findsOneWidget);

    branch.checkOut('other');
    await tester.pump();
    expect(find.text('other'), findsOneWidget);
    expect(find.text('main'), findsNothing);
  });

  testWidgets('says whether files are changed, and how many', (tester) async {
    await show(tester);
    expect(find.text('clean'), findsNothing);
    branch.count(0);
    await tester.pump();
    expect(find.text('clean'), findsOneWidget);
    branch.count(3);
    await tester.pump();
    expect(find.text('clean'), findsNothing);
    expect(find.text('3 changed'), findsOneWidget);

    // The count is not shown when it cannot be kept right.
    branch.unwatched = true;
    branch.count(3);
    await tester.pump();
    expect(find.text('3 changed'), findsNothing);
    expect(find.text('not watched'), findsOneWidget);
  });

  testWidgets('follows the branch of another project when one is opened', (
    tester,
  ) async {
    await show(tester);
    final first = branch;
    await show(tester, projectDir: '/another');
    expect(branch, isNot(first));
    expect(branch.dir, '/another');
  });

  testWidgets('shows no branch where there is none', (tester) async {
    await show(tester);
    branch.name = null;
    branch.notifyListeners();
    await tester.pump();
    expect(find.byIcon(Icons.call_split), findsNothing);

    await show(tester, projectDir: null);
    expect(find.byIcon(Icons.call_split), findsNothing);
  });

  testWidgets('checks out the branch that is picked from the menu', (
    tester,
  ) async {
    await show(tester);
    await tester.tap(find.text('main'));
    await tester.pumpAndSettle();
    expect(find.text('locked'), findsOneWidget);

    await tester.tap(find.text('other'));
    await tester.pumpAndSettle();
    expect(branch.name, 'other');
    expect(find.text('other'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('says why git would not check a branch out', (tester) async {
    await show(tester);
    await tester.tap(find.text('main'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('locked'));
    await tester.pumpAndSettle();

    expect(branch.name, 'main');
    expect(find.text('Could not switch to locked'), findsOneWidget);
    expect(find.text('error: file.txt would be overwritten'), findsOneWidget);
  });

  testWidgets('shows how much is used, with the limit on the model in use', (
    tester,
  ) async {
    await show(
      tester,
      contextUsage: const ContextUsage(percent: 5, model: 'claude-fable-5-2'),
      plan: plan,
    );
    expect(used(tester), [
      'Context 5%',
      '5h 0.17',
      'Week 0.12',
      'Weekly Fable 0.23',
    ]);

    await show(
      tester,
      contextUsage: const ContextUsage(percent: 40, model: 'claude-opus-5-5'),
      plan: plan,
    );
    expect(used(tester), ['Context 40%', '5h 0.17', 'Week 0.12']);

    // Without a plan, as with an API key, there is the context alone.
    await show(tester, contextUsage: const ContextUsage(percent: 40));
    expect(used(tester), ['Context 40%']);

    await show(tester);
    expect(used(tester), isEmpty);
  });

  testWidgets('a click on what is used asks for it again', (tester) async {
    await show(tester, plan: plan);
    await tester.tap(find.text('5h'));
    expect(refreshes, 1);
  });
}
