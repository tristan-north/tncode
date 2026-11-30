import 'package:flutter/rendering.dart' show RenderSliver;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tncode/smooth_height.dart';

void main() {
  Future<void> pumpRow(
    WidgetTester tester, {
    required double height,
    bool fresh = false,
    double gap = 0,
  }) {
    return tester.pumpWidget(
      MaterialApp(
        home: ListView(
          children: [
            // A list does not keep a row with no height that it starts
            // with.
            const SizedBox(height: 50),
            SmoothHeight(
              fresh: fresh,
              gap: gap,
              child: SizedBox(height: height, child: const Text('row')),
            ),
          ],
        ),
      ),
    );
  }

  double height(WidgetTester tester) =>
      tester.getSize(find.byType(SmoothHeight)).height;

  testWidgets('a row that was there has its height at once', (tester) async {
    await pumpRow(tester, height: 100, gap: 20);
    expect(height(tester), 120);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('a row that has just come grows from nothing, its gap too', (
    tester,
  ) async {
    await pumpRow(tester, height: 100, gap: 20, fresh: true);
    expect(height(tester), 0);
    await tester.pump();
    await tester.pump(SmoothHeight.duration ~/ 2);
    expect(height(tester), inExclusiveRange(0, 120));
    await tester.pumpAndSettle();
    expect(height(tester), 120);
  });

  testWidgets('a row takes a new height over a moment', (tester) async {
    await pumpRow(tester, height: 100);
    await pumpRow(tester, height: 300);
    await tester.pump(SmoothHeight.duration ~/ 2);
    expect(height(tester), inExclusiveRange(100, 300));
    await tester.pumpAndSettle();
    expect(height(tester), 300);
  });

  testWidgets('a row that grows again on the way goes on from where it is', (
    tester,
  ) async {
    // As a message does with every word that Claude writes.
    await pumpRow(tester, height: 100);
    var before = height(tester);
    for (final goal in [200.0, 300.0, 400.0, 500.0]) {
      await pumpRow(tester, height: goal);
      await tester.pump(SmoothHeight.duration ~/ 8);
      // Never at the new height at once.
      expect(height(tester), greaterThan(before));
      expect(height(tester), lessThan(goal - 20));
      before = height(tester);
    }
    await tester.pumpAndSettle();
    expect(height(tester), 500);
  });

  testWidgets('what is behind a row has the height that the row has on the '
      'way down', (tester) async {
    await pumpRow(tester, height: 300);
    await pumpRow(tester, height: 100);
    await tester.pump(SmoothHeight.duration ~/ 2);
    final behind = tester.getSize(
      find.descendant(
        of: find.byType(SmoothHeight),
        matching: find.byType(DecoratedBox),
      ),
    );
    expect(behind.height, inExclusiveRange(100, 300));
    expect(behind.height, height(tester));
    await tester.pumpAndSettle();
  });

  group('a list that follows its end', () {
    late bool follow;
    late FollowingScrollController scroll;

    Future<void> pumpList(WidgetTester tester, {required double last}) {
      return tester.pumpWidget(
        MaterialApp(
          home: ListView(
            controller: scroll,
            children: [
              const SizedBox(height: 1000),
              SmoothHeight(child: SizedBox(height: last)),
            ],
          ),
        ),
      );
    }

    setUp(() {
      follow = true;
      scroll = FollowingScrollController(follow: () => follow);
    });

    testWidgets('is at its end in every frame in which it grows', (
      tester,
    ) async {
      await pumpList(tester, last: 100);
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      await pumpList(tester, last: 400);
      for (var i = 0; i < 6; i++) {
        await tester.pump(SmoothHeight.duration ~/ 6);
        expect(scroll.position.pixels, scroll.position.maxScrollExtent);
      }
      await tester.pumpAndSettle();
      expect(scroll.position.pixels, 1400 - 600);
    });

    testWidgets('stays where it is when it is not to follow', (tester) async {
      await pumpList(tester, last: 100);
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      follow = false;
      final at = scroll.position.pixels;
      await pumpList(tester, last: 400);
      await tester.pumpAndSettle();
      expect(scroll.position.pixels, at);
    });
  });

  group('a list around a centre', () {
    late bool follow;
    late FollowingScrollController scroll;
    final history = GlobalKey(), later = GlobalKey(), row = GlobalKey();

    /// A list with rows as high as [above] over its centre, the first of
    /// them nearest to it, and one as high as [below] under it.
    Future<void> pumpList(
      WidgetTester tester, {
      required List<double> above,
      double below = 0,
    }) {
      return tester.pumpWidget(
        MaterialApp(
          home: CustomScrollView(
            controller: scroll,
            center: later,
            anchor: 1,
            slivers: [
              SliverList.list(
                key: history,
                children: [
                  for (final (i, height) in above.indexed)
                    SmoothHeight(
                      key: i == 0 ? row : null,
                      onResize: scroll.resized,
                      child: SizedBox(height: height),
                    ),
                ],
              ),
              SliverToBoxAdapter(
                key: later,
                child: SmoothHeight(child: SizedBox(height: below)),
              ),
            ],
          ),
        ),
      );
    }

    double top(WidgetTester tester) => tester.getTopLeft(find.byKey(row)).dy;

    setUp(() {
      follow = true;
      scroll = FollowingScrollController(
        follow: () => follow,
        historyExtent: () =>
            (history.currentContext?.findRenderObject() as RenderSliver?)
                ?.geometry
                ?.scrollExtent,
      );
    });

    testWidgets('opens at its end, and stays there as rows come under it', (
      tester,
    ) async {
      await pumpList(tester, above: [500, 500]);
      expect(scroll.position.pixels, 0);
      expect(top(tester), 100);
      await pumpList(tester, above: [500, 500], below: 300);
      for (var i = 0; i < 6; i++) {
        await tester.pump(SmoothHeight.duration ~/ 6);
        expect(scroll.position.pixels, scroll.position.maxScrollExtent);
      }
      await tester.pumpAndSettle();
      expect(scroll.position.pixels, 300);
    });

    testWidgets('is at the top of the view when it is lower than the view', (
      tester,
    ) async {
      await pumpList(tester, above: [100, 100]);
      expect(tester.getTopLeft(find.byType(SmoothHeight).at(1)).dy, 0);
      expect(scroll.position.minScrollExtent, 400);
      expect(scroll.position.maxScrollExtent, 400);
      // It grows downwards, and is followed once it is higher than the view.
      await pumpList(tester, above: [100, 100], below: 300);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byType(SmoothHeight).at(1)).dy, 0);
      await pumpList(tester, above: [100, 100], below: 700);
      await tester.pumpAndSettle();
      expect(scroll.position.pixels, 700);
      expect(scroll.position.minScrollExtent, 400);
    });

    testWidgets('a row over the centre that gets higher keeps its top, when '
        'the list does not follow its end', (tester) async {
      await pumpList(tester, above: [500, 500]);
      follow = false;
      scroll.jumpTo(-200);
      await tester.pump();
      final at = top(tester);
      await pumpList(tester, above: [800, 500]);
      for (var i = 0; i < 6; i++) {
        await tester.pump(SmoothHeight.duration ~/ 6);
        expect(top(tester), moreOrLessEquals(at));
      }
      await tester.pumpAndSettle();
      expect(scroll.position.pixels, moreOrLessEquals(-500));
    });

    testWidgets('a row over the centre that gets higher keeps its bottom, '
        'when the list follows its end', (tester) async {
      await pumpList(tester, above: [500, 500]);
      await pumpList(tester, above: [800, 500]);
      await tester.pumpAndSettle();
      expect(scroll.position.pixels, 0);
      expect(top(tester), -200);
    });
  });
}
