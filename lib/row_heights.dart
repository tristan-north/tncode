import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// What tells how high a row can be expected to be: rows of a [kind] are
/// about as high as each other for the [weight] that each has, which is
/// how much it has to show. One with twice the weight is about twice as
/// high.
typedef RowSort = (Object kind, double weight);

/// How high the rows of a list were when they were last laid out, by what
/// the list knows each by.
///
/// A list only lays out the rows that are near the view, and takes the rest
/// to be as high on average as those. Rows of a conversation are of very
/// different heights, so that guess of how long the list is changes with
/// every row that comes into view, and the scroll bar changes size and
/// place with it. With this the list takes a row that it has laid out
/// before to be as high as it was then, and a row that it has not to be as
/// high for its weight as the rows of its kind that it has. The guess is
/// then the same whenever the view is back at a place, and gets better
/// with each row seen.
class RowHeights {
  final _rows = <Object, (RowSort sort, double height)>{};

  /// How much the rows of each kind that are known weigh together, and how
  /// high they are together. Under null are the rows of all kinds, and how
  /// many they are.
  final _kinds = <Object?, (double weight, double height)>{};

  void _set(Object id, RowSort sort, double height) {
    final was = _rows[id];
    if (was == (sort, height)) return;
    if (was != null) _add(was.$1, -1, -was.$2);
    _add(sort, 1, height);
    _rows[id] = (sort, height);
  }

  void _add(RowSort sort, int count, double height) {
    final (kind, weight) = sort;
    for (final (key, by) in [(kind, weight * count), (null, 1.0 * count)]) {
      final (weights, heights) = _kinds[key] ?? (0.0, 0.0);
      _kinds[key] = (weights + by, heights + height);
    }
  }

  /// How high [rows] are together, each given as what it is known by and
  /// its sort, or null when no row has been laid out yet.
  double? extentOf(Iterable<(Object id, RowSort sort)> rows) {
    final (count, height) = _kinds[null] ?? (0.0, 0.0);
    if (count < 0.5) return null;
    var extent = 0.0;
    for (final (id, sort) in rows) {
      final row = _rows[id];
      // A row that has changed its sort, as one that was opened, was laid
      // out as what it is no longer.
      if (row != null && row.$1 == sort) {
        extent += row.$2;
        continue;
      }
      final (weights, heights) = _kinds[sort.$1] ?? (0.0, 0.0);
      // A kind that no row has been laid out of is taken to be as high as
      // the rows are on average.
      extent += weights > 0 ? sort.$2 * heights / weights : height / count;
    }
    return extent;
  }
}

/// Builds the rows of a list whose length is guessed from [extentAfter],
/// which gives how high the rows after the one at an index are together.
class MeasuredRowsDelegate extends SliverChildBuilderDelegate {
  MeasuredRowsDelegate(
    super.builder, {
    required super.childCount,
    required this.extentAfter,
  });

  final double? Function(int index) extentAfter;

  @override
  double? estimateMaxScrollOffset(
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
  ) {
    final rest = extentAfter(lastIndex);
    return rest == null ? null : trailingScrollOffset + rest;
  }
}

/// Tells [heights] how high the row known by [id] is: as high as [child]
/// and the room [above] it.
class MeasuredRow extends SingleChildRenderObjectWidget {
  const MeasuredRow({
    super.key,
    required this.heights,
    required this.id,
    required this.sort,
    this.above = 0,
    super.child,
  });

  final RowHeights heights;
  final Object id;

  final RowSort sort;
  final double above;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasuredRow(heights, id, sort, above);

  @override
  void updateRenderObject(
    BuildContext context,
    // ignore: library_private_types_in_public_api
    _RenderMeasuredRow renderObject,
  ) {
    renderObject
      ..heights = heights
      ..id = id
      ..sort = sort
      ..above = above;
  }
}

class _RenderMeasuredRow extends RenderProxyBox {
  _RenderMeasuredRow(this.heights, this.id, this.sort, this.above);

  RowHeights heights;
  Object id;
  RowSort sort;
  double above;

  @override
  void performLayout() {
    super.performLayout();
    heights._set(id, sort, size.height + above);
  }
}
