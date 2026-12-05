import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tncode/row_heights.dart';
import 'package:tncode/smooth_height.dart';

void main() {
  /// A list of rows of [heights], each of the kind and weight that
  /// [sortOf] gives, that guesses its length from what it has measured.
  Widget list(
    RowHeights measured,
    ScrollController scroll,
    List<double> heights, {
    RowSort Function(int)? sortOf,
    int? fresh,
  }) {
    sortOf ??= (i) => ('row', 1);
    return MaterialApp(
      home: CustomScrollView(
        controller: scroll,
        slivers: [
          SliverList(
            delegate: MeasuredRowsDelegate(
              (context, i) => SmoothHeight(
                key: ValueKey(i == fresh ? 'fresh' : '$i'),
                fresh: i == fresh,
                child: MeasuredRow(
                  heights: measured,
                  id: i == fresh ? 'fresh' : i,
                  sort: sortOf!(i),
                  child: SizedBox(height: heights[i]),
                ),
              ),
              childCount: heights.length,
              extentAfter: (last) => measured.extentOf([
                for (var i = last + 1; i < heights.length; i++) (i, sortOf!(i)),
              ]),
            ),
          ),
        ],
      ),
    );
  }

  testWidgets('a list is as long when the view is back where it was', (
    tester,
  ) async {
    final measured = RowHeights();
    final scroll = ScrollController();
    // Rows of very different heights: a guess from the rows in view alone
    // would change with every one that came into it.
    final heights = [for (var i = 0; i < 60; i++) i % 7 == 0 ? 900.0 : 40.0];
    await tester.pumpWidget(list(measured, scroll, heights));
    final ends = <double, double>{};
    for (var to = 0.0; to <= 4000; to += 250) {
      scroll.jumpTo(to);
      await tester.pump();
      ends[to] = scroll.position.maxScrollExtent;
    }
    final seen = ends[4000.0]!;
    for (var to = 4000.0; to >= 0; to -= 250) {
      scroll.jumpTo(to);
      await tester.pump();
      expect(scroll.position.maxScrollExtent, seen);
    }
  });

  testWidgets('a row that was not laid out is as high for its weight as '
      'the rows of its kind that were', (tester) async {
    final measured = RowHeights();
    final scroll = ScrollController();
    // Short rows and, out of view, long ones that weigh ten times as much.
    final heights = [for (var i = 0; i < 40; i++) i < 30 ? 50.0 : 500.0];
    await tester.pumpWidget(
      list(measured, scroll, heights, sortOf: (i) => ('text', heights[i])),
    );
    final real = heights.reduce((a, b) => a + b) - 600;
    expect(scroll.position.maxScrollExtent, moreOrLessEquals(real));
  });

  testWidgets('a row that has just come counts as what it will be', (
    tester,
  ) async {
    final measured = RowHeights();
    final scroll = ScrollController();
    final heights = [for (var i = 0; i < 40; i++) 100.0];
    await tester.pumpWidget(list(measured, scroll, heights));
    expect(scroll.position.maxScrollExtent, 4000 - 600);
    // The row has no height yet. The rows out of view are taken to be no
    // lower for it: the list is only short of what the row is yet to grow.
    await tester.pumpWidget(list(measured, scroll, heights, fresh: 1));
    expect(scroll.position.maxScrollExtent, 4000 - 600 - 100);
    await tester.pumpAndSettle();
    expect(scroll.position.maxScrollExtent, 4000 - 600);
  });
}
