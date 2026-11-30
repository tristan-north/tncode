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
    required this.child,
  });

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
            child: SizedBox(height: widget.gap),
          ),
        DecoratedBox(
          decoration: widget.decoration,
          child: _Chase(vsync: this, fresh: widget.fresh, child: widget.child),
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
  const _Chase({required this.vsync, required this.fresh, super.child});

  final TickerProvider vsync;
  final bool fresh;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderChase(vsync: vsync, fresh: fresh);
}

class _RenderChase extends RenderProxyBox {
  _RenderChase({required TickerProvider vsync, required this.fresh}) {
    _ticker = vsync.createTicker(_tick);
  }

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

/// The controller of a list that stays at its end while what is in it
/// grows, for as long as [follow] says so. The list is put at its new end
/// while it is laid out, in the frame that it grows in: put there after the
/// frame, it would be seen to fall behind and catch up.
class FollowingScrollController extends ScrollController {
  FollowingScrollController({required this.follow});

  final bool Function() follow;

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
  });

  final bool Function() follow;

  /// How often the list has been put at its end while it was laid out this
  /// time. The end of a list is a guess until the rows there are laid out,
  /// and a list that was sent after its end without end would not get done.
  int _moves = 0;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    if (hasPixels &&
        maxScrollExtent > pixels + 0.01 &&
        _moves < 4 &&
        follow()) {
      if (_moves++ == 0) Future.microtask(() => _moves = 0);
      correctPixels(maxScrollExtent);
      super.applyContentDimensions(minScrollExtent, maxScrollExtent);
      // Has the list laid out again, where it now is.
      return false;
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}
