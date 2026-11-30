import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'rewind.dart';
import 'sessions.dart';
import 'theme.dart';

/// What `/rewind` shows in the place of the box that a prompt is typed in:
/// the prompts of the session, to pick the one that the conversation goes
/// back to before.
///
/// Up and Down, or J and K, pick, Enter rewinds to before the prompt that is picked, and
/// Escape closes the panel.
class RewindPanel extends StatefulWidget {
  const RewindPanel({super.key, required this.rewinder, required this.onDone});

  final Rewinder rewinder;

  /// Called when the panel is done with: with the prompt that the
  /// conversation was rewound to before, or with null when the conversation
  /// is as it was.
  final ValueChanged<RewindPoint?> onDone;

  @override
  State<RewindPanel> createState() => _RewindPanelState();
}

class _RewindPanelState extends State<RewindPanel> {
  static const _rowHeight = 28.0;
  static const _rowsShown = 8;

  final _focus = FocusNode();
  final _scroll = ScrollController();

  /// The prompts, the oldest first. Null until they are read.
  List<RewindPoint>? _points;

  /// The index of the prompt that is picked.
  int _picked = 0;

  /// Why the rewind could not be done.
  String? _problem;

  @override
  void initState() {
    super.initState();
    // The panel takes the keyboard from the box that it took the place of.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
    widget.rewinder.rewindPoints().then((points) {
      if (!mounted) return;
      setState(() {
        _points = points;
        _picked = points.isEmpty ? 0 : points.length - 1;
      });
      // The latest prompt is at the end of the list.
      WidgetsBinding.instance.addPostFrameCallback((_) => _showPicked());
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _showPicked() {
    if (!mounted || !_scroll.hasClients) return;
    final position = _scroll.position;
    final top = _picked * _rowHeight;
    final bottom = top + _rowHeight;
    if (top < position.pixels) {
      _scroll.jumpTo(top);
    } else if (bottom > position.pixels + position.viewportDimension) {
      _scroll.jumpTo(bottom - position.viewportDimension);
    }
  }

  void _move(int step) {
    final count = _points?.length ?? 0;
    if (count == 0) return;
    setState(() {
      _picked = (_picked + step).clamp(0, count - 1);
      _problem = null;
    });
    _showPicked();
  }

  void _rewind(int index) {
    final point = _points![index];
    final problem = widget.rewinder.rewind(point);
    if (problem == null) return widget.onDone(point);
    setState(() {
      _picked = index;
      _problem = problem;
    });
  }

  void _enter() {
    if (_points?.isNotEmpty ?? false) _rewind(_picked);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
        const SingleActivator(LogicalKeyboardKey.keyJ): () => _move(1),
        const SingleActivator(LogicalKeyboardKey.keyK): () => _move(-1),
        const SingleActivator(LogicalKeyboardKey.enter): _enter,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): _enter,
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            widget.onDone(null),
      },
      child: Focus(
        focusNode: _focus,
        child: Container(
          decoration: BoxDecoration(
            color: colors.surfaceContainer,
            border: Border.all(color: colors.primary.withValues(alpha: 0.6)),
            borderRadius: BorderRadius.circular(8),
          ),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Rewind the conversation to before which prompt?',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              _buildPoints(colors),
              if (_problem case final problem?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
                  child: Text(
                    problem,
                    style: TextStyle(fontSize: 12, color: colors.error),
                  ),
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '↑↓ or J K to pick  ·  Enter to rewind  ·  Esc to close',
                      style: TextStyle(
                        fontSize: 11,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => widget.onDone(null),
                    child: const Text('Cancel'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPoints(ColorScheme colors) {
    final points = _points;
    final dim = TextStyle(fontSize: 13, color: colors.onSurfaceVariant);
    if (points == null) return Text('Reading the session…', style: dim);
    if (points.isEmpty) {
      return Text('This session has no prompt to rewind to.', style: dim);
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: _rowsShown * _rowHeight),
      child: ListView.builder(
        controller: _scroll,
        shrinkWrap: true,
        itemExtent: _rowHeight,
        itemCount: points.length,
        itemBuilder: (context, i) => InkWell(
          // The keyboard stays with the panel.
          canRequestFocus: false,
          onTap: () => _rewind(i),
          child: Container(
            color: i == _picked ? colors.primary.withValues(alpha: 0.16) : null,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            alignment: Alignment.centerLeft,
            child: _PointLine(points[i], picked: i == _picked),
          ),
        ),
      ),
    );
  }
}

/// A prompt in one line: when it was sent, and the start of its text.
class _PointLine extends StatelessWidget {
  const _PointLine(this.point, {required this.picked});

  final RewindPoint point;
  final bool picked;

  static String _two(int n) => n.toString().padLeft(2, '0');

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final time = point.time;
    final now = DateTime.now();
    final today =
        time != null &&
        time.year == now.year &&
        time.month == now.month &&
        time.day == now.day;
    final images = point.images;
    final text = [
      point.text.replaceAll(RegExp(r'\s+'), ' ').trim(),
      if (images > 0) '[$images ${images == 1 ? 'image' : 'images'}]',
    ].where((part) => part.isNotEmpty).join(' ');
    return Row(
      children: [
        SizedBox(
          width: 92,
          child: Text(
            time == null
                ? ''
                : '${today ? '' : '${_two(time.day)}/${_two(time.month)} '}'
                      '${_two(time.hour)}:${_two(time.minute)}',
            style: monoStyle.copyWith(
              fontSize: 11,
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              color: picked ? colors.primary : colors.onSurface,
            ),
          ),
        ),
      ],
    );
  }
}
