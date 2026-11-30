import 'dart:math';

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// Takes the height of [child] over a moment when it changes, in place of
/// at once: a row of a conversation that is opened, or that Claude is still
/// writing. A row that is [fresh], one that has just come, grows from
/// nothing.
///
/// [decoration] is drawn behind the child at the height that the row has on
/// the way, so that a row that gets lower is not followed by a gap. [gap]
/// is the room above the row, which a fresh row grows as well.
class SmoothHeight extends StatefulWidget {
  const SmoothHeight({
    super.key,
    this.fresh = false,
    this.gap = 0,
    this.decoration = const BoxDecoration(),
    this.onResize,
    required this.child,
  });

  /// Called while the row is laid out with how much higher it is than it
  /// was when it was last laid out, for every step on the way.
  final void Function(double delta)? onResize;

  static const duration = Duration(milliseconds: 360);

  /// Whether the child was not there a moment ago. Only looked at when this
  /// is first built.
  final bool fresh;
  final double gap;
  final Decoration decoration;
  final Widget child;

  @override
  State<SmoothHeight> createState() => _SmoothHeightState();
}

class _SmoothHeightState extends State<SmoothHeight>
    with TickerProviderStateMixin {
  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.gap > 0)
          _Chase(
            vsync: this,
            fresh: widget.fresh,
            onResize: widget.onResize,
            child: SizedBox(height: widget.gap),
          ),
        DecoratedBox(
          decoration: widget.decoration,
          child: _Chase(
            vsync: this,
            fresh: widget.fresh,
            onResize: widget.onResize,
            child: widget.child,
          ),
        ),
      ],
    );
  }
}

/// Is as high as its child was a moment ago, on the way to as high as the
/// child is now, and shows no more of the child than that.
///
/// [AnimatedSize] is not used for this: when its child changes height
/// again while it is on the way, as a message does with every word that
/// Claude writes, it gives up and takes the new height at once.
class _Chase extends SingleChildRenderObjectWidget {
  const _Chase({
    required this.vsync,
    required this.fresh,
    this.onResize,
    super.child,
  });

  final TickerProvider vsync;
  final bool fresh;
  final void Function(double delta)? onResize;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderChase(vsync: vsync, fresh: fresh)..onResize = onResize;

  @override
  void updateRenderObject(BuildContext context, _RenderChase renderObject) {
    renderObject.onResize = onResize;
  }
}

class _RenderChase extends RenderProxyBox {
  _RenderChase({required TickerProvider vsync, required this.fresh}) {
    _ticker = vsync.createTicker(_tick);
  }

  void Function(double delta)? onResize;

  /// The height when this was last laid out.
  double? _laidOut;

  /// Whether the first height is nothing, and not the child's.
  final bool fresh;
  late final Ticker _ticker;

  /// The height now, and the child's, which it is on the way to.
  double? _height;
  double _goal = 0;

  /// When the height was last moved, by the ticker's clock.
  Duration _moved = Duration.zero;

  /// The part of the way that is left after this long is 1/e of it, which
  /// leaves about a fiftieth after [SmoothHeight.duration].
  static final double _pace =
      SmoothHeight.duration.inMicroseconds / Duration.microsecondsPerSecond / 4;

  void _tick(Duration elapsed) {
    final passed =
        (elapsed - _moved).inMicroseconds / Duration.microsecondsPerSecond;
    _moved = elapsed;
    final height = _height!;
    final left = (_goal - height) * exp(-passed / _pace);
    if (left.abs() < 0.5) {
      _height = _goal;
      _ticker.stop();
    } else {
      _height = _goal - left;
    }
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints, parentUsesSize: true);
    _goal = child.size.height;
    final height = _height ??= fresh ? 0 : _goal;
    if (height != _goal && !_ticker.isActive) {
      _moved = Duration.zero;
      _ticker.start();
    }
    size = constraints.constrain(Size(child.size.width, height));
    final before = _laidOut;
    _laidOut = size.height;
    if (before != null && before != size.height) {
      onResize?.call(size.height - before);
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null || size.height <= 0) return;
    if (child.size.height <= size.height) {
      context.paintChild(child, offset);
    } else {
      layer = context.pushClipRect(
        needsCompositing,
        offset,
        Offset.zero & size,
        super.paint,
        oldLayer: layer as ClipRectLayer?,
      );
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }
}

/// The controller of the list of a conversation, which is a scroll view
/// around a centre: the rows that were there when the conversation was
/// opened are above it and grow upwards from it, and those that have come
/// since are below it. At 0 the centre is at the bottom of the view.
///
/// - The list stays at its end while what is in it grows, for as long as
///   [follow] says so. It is put at its new end while it is laid out, in
///   the frame that it grows in: put there after the frame, it would be
///   seen to fall behind and catch up.
/// - A conversation that is lower than the view is at the top of it, given
///   [historyExtent], the height of what is above the centre.
/// - A row above the centre that gets higher keeps its bottom where it
///   was. When it tells of that with [resized], and the list is not
///   following its end, the list moves so that the row keeps its top
///   where it was, as a row below the centre does.
class FollowingScrollController extends ScrollController {
  FollowingScrollController({required this.follow, this.historyExtent});

  final bool Function() follow;
  final double? Function()? historyExtent;

  /// Tells that a row above the centre is [delta] higher than it was. To
  /// be called while the row is laid out.
  void resized(double delta) {
    for (final position in positions) {
      (position as _FollowingPosition)._resized += delta;
    }
  }

  // When one list takes the place of another, the new one is made before
  // the old one is gone. The controller is only ever of the new one.
  @override
  void attach(ScrollPosition position) {
    positions.toList().forEach(super.detach);
    super.attach(position);
  }

  @override
  void detach(ScrollPosition position) {
    if (positions.contains(position)) super.detach(position);
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    return _FollowingPosition(
      physics: physics,
      context: context,
      oldPosition: oldPosition,
      initialPixels: initialScrollOffset,
      keepScrollOffset: keepScrollOffset,
      debugLabel: debugLabel,
      follow: follow,
      historyExtent: historyExtent,
    );
  }
}

class _FollowingPosition extends ScrollPositionWithSingleContext {
  _FollowingPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
    super.initialPixels,
    super.keepScrollOffset,
    super.debugLabel,
    required this.follow,
    required this.historyExtent,
  });

  final bool Function() follow;
  final double? Function()? historyExtent;

  /// How much higher the rows above the centre have got since the list was
  /// last put where it is.
  double _resized = 0;

  /// How often the list has been put at its end while it was laid out this
  /// time. The end of a list is a guess until the rows there are laid out,
  /// and a list that was sent after its end without end would not get done.
  int _moves = 0;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    // The view cannot show less than the top of what is above the centre,
    // which is further down than 0 when that is lower than the view.
    final history = historyExtent?.call();
    if (history != null && history < viewportDimension) {
      minScrollExtent = viewportDimension - history;
      maxScrollExtent = max(maxScrollExtent, minScrollExtent);
    }
    final resized = _resized;
    _resized = 0;
    if (hasPixels) {
      var to = pixels;
      if (follow()) {
        if (maxScrollExtent > pixels + 0.01 && _moves < 4) {
          if (_moves++ == 0) Future.microtask(() => _moves = 0);
          to = maxScrollExtent;
        }
      } else {
        to -= resized;
      }
      to = to.clamp(minScrollExtent, maxScrollExtent);
      if ((to - pixels).abs() > 0.01) {
        correctPixels(to);
        super.applyContentDimensions(minScrollExtent, maxScrollExtent);
        // Has the list laid out again, where it now is.
        return false;
      }
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}
