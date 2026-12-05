import 'dart:math' as math;
import 'dart:ui' show BoxHeightStyle;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'annotations.dart';
import 'conversation.dart' show EntryName;

/// The highlighter colour of annotated text.
const highlightColor = Color(0xFFFFB02E);

/// The brighter colour of the annotation that the comment box is open on or
/// the pointer is over.
const brightHighlightColor = Color(0xFFFFD84D);

/// How see-through a highlight is: an annotation's, that of one drawn in
/// the brighter colour, that of a word that Shift+click would pick, and
/// that of an annotation at the start of its flash.
const _opacity = 0.3;
const _litOpacity = 0.45;
const _hoverOpacity = 0.2;
const _flashOpacity = 0.75;

/// Operations that an [Annotatable] exposes to the [AnnotationLayer] above it.
abstract interface class AnnotatableTarget {
  EntryName get name;
  Mark? mark(int start, int end);
  Mark? wordAt(Offset position);
  Mark? wordNear(Offset position);
  Annotation? annotationAt(Offset position);
}

/// Provides the set of mounted [AnnotatableTarget]s to [Annotatable] widgets
/// beneath an [AnnotationLayer].
class AnnotationScope extends InheritedWidget {
  const AnnotationScope({
    super.key,
    required this.targets,
    required super.child,
  });

  final Set<AnnotatableTarget> targets;

  static Set<AnnotatableTarget>? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AnnotationScope>()?.targets;

  @override
  bool updateShouldNotify(AnnotationScope old) =>
      !identical(targets, old.targets);
}

/// A reply whose text can be annotated: it tells the [AnnotationLayer]
/// above what words it has and highlights its annotated text.
class Annotatable extends StatefulWidget {
  const Annotatable({
    super.key,
    required this.name,
    required this.board,
    required this.child,
  });

  final EntryName name;
  final Annotations board;
  final Widget child;

  @override
  State<Annotatable> createState() => _AnnotatableState();
}

class _AnnotatableState extends State<Annotatable>
    with SingleTickerProviderStateMixin
    implements AnnotatableTarget {
  final _highlightsKey = GlobalKey();
  Set<AnnotatableTarget>? _targets;

  /// Runs while an annotation made by picking words flashes, and the
  /// annotation that last did.
  late final _flash = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 500),
    value: 1,
  );
  Annotation? _flashed;

  _RenderHighlights get _highlights =>
      _highlightsKey.currentContext!.findRenderObject() as _RenderHighlights;

  Iterable<Annotation> get _annotations => widget.board.inReply(widget.name);

  @override
  EntryName get name => widget.name;

  @override
  void initState() {
    super.initState();
    _flashed = widget.board.flashed;
    widget.board.addListener(_onBoardChanged);
  }

  @override
  void didUpdateWidget(Annotatable old) {
    super.didUpdateWidget(old);
    if (!identical(old.board, widget.board)) {
      old.board.removeListener(_onBoardChanged);
      widget.board.addListener(_onBoardChanged);
    }
  }

  void _onBoardChanged() {
    final flashed = widget.board.flashed;
    if (identical(flashed, _flashed)) return;
    _flashed = flashed;
    if (flashed != null && flashed.mark.entry == widget.name) {
      _flash.forward(from: 0);
    }
  }

  /// The colour of [annotation]'s highlight, see-through as it is drawn.
  Color _colorOf(Annotation annotation) {
    final board = widget.board;
    final lit = annotation == board.open || annotation == board.hovered;
    final rest = (lit ? brightHighlightColor : highlightColor).withValues(
      alpha: lit ? _litOpacity : _opacity,
    );
    if (_flash.isAnimating && identical(annotation, _flashed)) {
      final faded = Curves.easeOut.transform(_flash.value);
      return Color.lerp(
        brightHighlightColor.withValues(alpha: _flashOpacity),
        rest,
        faded,
      )!;
    }
    return rest;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = AnnotationScope.maybeOf(context);
    if (!identical(next, _targets)) {
      _targets?.remove(this);
      _targets = next;
      _targets?.add(this);
    }
  }

  @override
  void dispose() {
    _targets?.remove(this);
    widget.board.removeListener(_onBoardChanged);
    _flash.dispose();
    super.dispose();
  }

  /// The part of this reply between [start] and [end], if there is text in
  /// it.
  @override
  Mark? mark(int start, int end) {
    final quote = _highlights.textIn(start, end).trim();
    if (quote.isEmpty) return null;
    return Mark(widget.name, start, end, quote);
  }

  /// The word of this reply at [position] on the screen.
  @override
  Mark? wordAt(Offset position) {
    final word = _highlights.wordAt(_highlights.globalToLocal(position));
    return word == null ? null : mark(word.$1, word.$2);
  }

  /// The word of this reply to pick up to when the pointer is at
  /// [position] on the screen, which need not be on a word.
  @override
  Mark? wordNear(Offset position) {
    final word = _highlights.wordNear(_highlights.globalToLocal(position));
    return word == null ? null : mark(word.$1, word.$2);
  }

  /// The annotation whose highlight is at [position] on the screen.
  @override
  Annotation? annotationAt(Offset position) {
    final local = _highlights.globalToLocal(position);
    for (final annotation in _annotations) {
      final mark = annotation.mark;
      final boxes = _highlights.boxes(mark.start, mark.end);
      if (boxes.any((box) => box.contains(local))) return annotation;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.board, _flash]),
      builder: (context, child) => _Highlights(
        key: _highlightsKey,
        ranges: [
          for (final annotation in _annotations)
            (annotation.mark.start, annotation.mark.end, _colorOf(annotation)),
          if (widget.board.picked case final mark?
              when mark.entry == widget.name)
            (
              mark.start,
              mark.end,
              brightHighlightColor.withValues(
                alpha: widget.board.pickedIsHover ? _hoverOpacity : _litOpacity,
              ),
            ),
        ],
        child: child,
      ),
      // A wide code block scrolls sideways under its highlights.
      child: NotificationListener<ScrollNotification>(
        onNotification: (_) {
          _highlights.markNeedsPaint();
          return false;
        },
        child: MouseRegion(
          opaque: false,
          onHover: (event) =>
              widget.board.setHovered(annotationAt(event.position)),
          onExit: (_) => widget.board.setHovered(null),
          child: widget.child,
        ),
      ),
    );
  }
}

class _Highlights extends SingleChildRenderObjectWidget {
  const _Highlights({super.key, required this.ranges, super.child});

  /// Each a start, an end and the colour to draw it in, which is as
  /// see-through as the highlight is to be.
  final List<(int, int, Color)> ranges;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHighlights(ranges);

  @override
  void updateRenderObject(BuildContext context, _RenderHighlights render) {
    render.ranges = ranges;
  }
}

/// A run of selectable text in a paragraph under a [_RenderHighlights].
/// [offset] is how many characters of the reply come before it, and [clip]
/// the part of the reply it can be seen in when something clips it.
typedef _Piece = ({
  RenderParagraph paragraph,
  String text,
  int from,
  int to,
  int offset,
  Rect? clip,
});

const _cornerRadius = 2.5;

final _placeholder = String.fromCharCode(PlaceholderSpan.placeholderCodeUnit);

/// Draws highlights over ranges of the text beneath it. The ranges count
/// characters through its paragraphs in order, leaving out the widgets set
/// within their text.
class _RenderHighlights extends RenderProxyBox {
  _RenderHighlights(this._ranges);

  List<(int, int, Color)> _ranges;
  set ranges(List<(int, int, Color)> value) {
    if (listEquals(value, _ranges)) return;
    _ranges = value;
    markNeedsPaint();
  }

  List<_Piece> _pieces() {
    final pieces = <_Piece>[];
    var offset = 0;
    void visit(RenderObject object, Rect? clip) {
      if (object is RenderParagraph) {
        final text = object.text.toPlainText(includeSemanticsLabels: false);
        var from = 0;
        while (from < text.length) {
          var to = text.indexOf(_placeholder, from);
          if (to < 0) to = text.length;
          if (to > from) {
            pieces.add((
              paragraph: object,
              text: text,
              from: from,
              to: to,
              offset: offset,
              clip: clip,
            ));
            offset += to - from;
          }
          from = to + 1;
        }
      }
      object.visitChildren((child) {
        var inner = clip;
        final own = object.describeApproximatePaintClip(child);
        if (own != null) {
          final rect = MatrixUtils.transformRect(
            object.getTransformTo(this),
            own,
          );
          inner = inner?.intersect(rect) ?? rect;
        }
        visit(child, inner);
      });
    }

    visit(this, null);
    return pieces;
  }

  /// The parts of the paragraphs that lie between [start] and [end].
  Iterable<(_Piece, TextSelection)> _within(int start, int end) sync* {
    for (final piece in _pieces()) {
      final a = math.max(start - piece.offset, 0) + piece.from;
      final b = math.min(end - piece.offset + piece.from, piece.to);
      if (a < b) yield (piece, TextSelection(baseOffset: a, extentOffset: b));
    }
  }

  /// The start and the end of the word drawn at [point]. A word is what
  /// stands between two spaces, punctuation included.
  (int, int)? wordAt(Offset point) {
    // Most of the replies are not under the pointer.
    if (!(Offset.zero & size).contains(point)) return null;
    for (final piece in _pieces()) {
      if (piece.clip?.contains(point) == false) continue;
      final paragraph = piece.paragraph;
      final local = paragraph.globalToLocal(point, ancestor: this);
      if (!(Offset.zero & paragraph.size).contains(local)) continue;
      final text = piece.text;
      final at = paragraph.getPositionForOffset(local).offset;
      // The position is between two characters, and the pointer can be on
      // either.
      for (final index in [at, at - 1]) {
        if (index < piece.from || index >= piece.to) continue;
        if (_isSpace(text[index])) continue;
        final (start, end) = _wordBounds(piece, index);
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: start, extentOffset: end),
          boxHeightStyle: BoxHeightStyle.max,
        );
        if (!boxes.any((box) => box.toRect().contains(local))) continue;
        final shift = piece.offset - piece.from;
        return (start + shift, end + shift);
      }
    }
    return null;
  }

  /// The word to pick up to when the pointer is at [point]: the word there,
  /// or else the last word of the line that the pointer is past the end of,
  /// the first word of the line that it is before the start of, the last
  /// word of the line above when it is between two paragraphs, and the first
  /// or the last word of all when it is above or below the text. Null when
  /// the pointer is between two words of a line.
  (int, int)? wordNear(Offset point) {
    final exact = wordAt(point);
    if (exact != null) return exact;
    final pieces = _pieces();
    if (pieces.isEmpty) return null;
    if (point.dy < 0) return _wordFrom(pieces.first, pieces.first.from, 1);
    if (point.dy >= size.height) {
      return _wordFrom(pieces.last, pieces.last.to - 1, -1);
    }
    // The ends of the line at the pointer's height, which can be made of
    // several paragraphs side by side, as a list item is with its bullet.
    // Failing a line there, the end of the lowest line above.
    (_Piece, Rect)? left, right, above;
    for (final piece in pieces) {
      final paragraph = piece.paragraph;
      final transform = paragraph.getTransformTo(this);
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: piece.from, extentOffset: piece.to),
        boxHeightStyle: BoxHeightStyle.max,
      );
      for (final box in boxes) {
        final rect = MatrixUtils.transformRect(transform, box.toRect());
        if (rect.width <= 0) continue;
        if (rect.top <= point.dy && point.dy < rect.bottom) {
          if (left == null || rect.left < left.$2.left) left = (piece, rect);
          if (right == null || rect.right > right.$2.right) {
            right = (piece, rect);
          }
        } else if (rect.bottom <= point.dy) {
          final last = above?.$2;
          if (last == null ||
              rect.bottom > last.bottom + 0.5 ||
              (rect.bottom > last.bottom - 0.5 && rect.right > last.right)) {
            above = (piece, rect);
          }
        }
      }
    }
    // The word at an end of a line, which is the right end unless [atLeft].
    (int, int)? atEnd((_Piece, Rect) line, {bool atLeft = false}) {
      final (piece, rect) = line;
      final paragraph = piece.paragraph;
      final inside = Offset(
        atLeft ? rect.left + 0.5 : rect.right - 0.5,
        rect.center.dy,
      );
      final at = paragraph
          .getPositionForOffset(paragraph.globalToLocal(inside, ancestor: this))
          .offset;
      return _wordFrom(piece, atLeft ? at : at - 1, atLeft ? 1 : -1);
    }

    if (right == null || left == null) {
      return above == null ? null : atEnd(above);
    }
    if (point.dx >= right.$2.right) return atEnd(right);
    if (point.dx < left.$2.left) return atEnd(left, atLeft: true);
    return null;
  }

  /// The start and the end of the word of [piece] that is at [index] of its
  /// paragraph's text, or the first one found from there by going on in
  /// [direction], which is 1 or -1.
  (int, int)? _wordFrom(_Piece piece, int index, int direction) {
    final text = piece.text;
    var at = index.clamp(piece.from, piece.to - 1);
    while (_isSpace(text[at])) {
      at += direction;
      if (at < piece.from || at >= piece.to) return null;
    }
    final (start, end) = _wordBounds(piece, at);
    final shift = piece.offset - piece.from;
    return (start + shift, end + shift);
  }

  static bool _isSpace(String character) => character.trim().isEmpty;

  /// The start and the end, in the text of [piece]'s paragraph, of the word
  /// that the character at [index] is in.
  static (int, int) _wordBounds(_Piece piece, int index) {
    final text = piece.text;
    var start = index, end = index + 1;
    while (start > piece.from && !_isSpace(text[start - 1])) {
      start--;
    }
    while (end < piece.to && !_isSpace(text[end])) {
      end++;
    }
    return (start, end);
  }

  /// Where the text between [start] and [end] is drawn. Each box is as tall
  /// as its line, so the boxes of a paragraph's lines meet.
  Iterable<Rect> boxes(int start, int end) sync* {
    for (final (piece, selection) in _within(start, end)) {
      final transform = piece.paragraph.getTransformTo(this);
      final boxes = piece.paragraph.getBoxesForSelection(
        selection,
        boxHeightStyle: BoxHeightStyle.max,
      );
      for (final box in boxes) {
        var rect = MatrixUtils.transformRect(transform, box.toRect());
        final clip = piece.clip;
        if (clip != null) rect = rect.intersect(clip);
        if (rect.width > 0 && rect.height > 0) yield rect;
      }
    }
  }

  /// The text between [start] and [end], with a line break between
  /// paragraphs, or a space between ones that are side by side, as a list
  /// item is with its bullet.
  String textIn(int start, int end) {
    final buffer = StringBuffer();
    RenderParagraph? previous;
    var bottom = 0.0;
    for (final (piece, selection) in _within(start, end)) {
      final paragraph = piece.paragraph;
      final rect = MatrixUtils.transformRect(
        paragraph.getTransformTo(this),
        Offset.zero & paragraph.size,
      );
      if (previous != null && previous != paragraph) {
        buffer.write(rect.top < bottom - 1 ? ' ' : '\n');
      }
      buffer.write(selection.textInside(piece.text));
      previous = paragraph;
      bottom = rect.bottom;
    }
    return buffer.toString();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    // Over the text rather than under it, because code has a background of
    // its own that would hide them.
    for (final (start, end, tint) in _ranges) {
      // One box for each line of text.
      final lines = <Rect>[];
      for (final box in boxes(start, end)) {
        final rect = box.shift(offset);
        final last = lines.lastOrNull;
        if (last != null &&
            (last.top - rect.top).abs() < 0.5 &&
            (last.bottom - rect.bottom).abs() < 0.5 &&
            rect.left <= last.right + 1 &&
            rect.right >= last.left - 1) {
          lines.last = last.expandToInclude(rect);
        } else {
          lines.add(rect);
        }
      }
      final shape = Path();
      for (final line in lines) {
        shape.addRect(line.deflate(1));
      }
      // A thick outline with round joins rounds the corners that point out
      // of the shape. The boxes and their outlines overlap, so they are
      // drawn solid on a layer and the layer is made see-through as a whole:
      // laid on one by one, the colour would be darker wherever two of them
      // overlap.
      final color = tint.withValues(alpha: 1);
      final solid = Paint()..color = color;
      final canvas = context.canvas;
      canvas.saveLayer(
        shape.getBounds().inflate(_cornerRadius),
        Paint()..color = tint,
      );
      canvas.drawPath(shape, solid);
      canvas.drawPath(
        shape,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2 * _cornerRadius
          ..strokeJoin = StrokeJoin.round,
      );
      // The corners that point into the shape are where one line stops
      // short of the line above or below it. Each is rounded by filling it
      // in, up to a quarter circle.
      for (var i = 1; i < lines.length; i++) {
        if ((lines[i].top - lines[i - 1].bottom).abs() > 1) continue;
        // The lines as drawn, outline included.
        final above = lines[i - 1].inflate(_cornerRadius - 1);
        final below = lines[i].inflate(_cornerRadius - 1);
        if (above.left >= below.right || below.left >= above.right) continue;
        for (final side in const [-1.0, 1.0]) {
          final a = side < 0 ? above.left : above.right;
          final b = side < 0 ? below.left : below.right;
          if ((a - b).abs() < 2 * _cornerRadius) continue;
          final aboveIsShort = side < 0 ? a > b : a < b;
          final corner = aboveIsShort
              ? Offset(a, below.top)
              : Offset(b, above.bottom);
          final outward = Offset(
            side * _cornerRadius,
            aboveIsShort ? -_cornerRadius : _cornerRadius,
          );
          canvas.drawPath(
            Path.combine(
              PathOperation.difference,
              // Starts a little inside the shape, to leave no seam.
              Path()..addRect(
                Rect.fromPoints(corner - outward * 0.2, corner + outward),
              ),
              Path()..addOval(
                Rect.fromCircle(
                  center: corner + outward,
                  radius: _cornerRadius,
                ),
              ),
            ),
            solid,
          );
        }
      }
      canvas.restore();
    }
  }
}
