import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'tile_puzzle.dart';

/// Tells the time for every indicator. The indicator moves to a new row of
/// the list each time Claude says or does something more, and is made anew
/// there: a puzzle that started over each time would be seen to jump.
final _clock = Stopwatch()..start();

/// The puzzle of every indicator.
final _puzzle = PuzzleLoop();

/// Shows that Claude is at work: a small puzzle of sliding tiles that is
/// shuffled and solved over and over, with the name of the model at its left
/// and the effort at its right.
class WorkingIndicator extends StatefulWidget {
  const WorkingIndicator({super.key, this.model, this.effort});

  /// The id of the model answering the current turn, such as `claude-opus-5-5`.
  final String? model;

  /// The effort level applied to the current turn, such as `medium` or `high`.
  final String? effort;

  /// The width and height of the puzzle.
  static const puzzleSize = 22.0;

  @override
  State<WorkingIndicator> createState() => _WorkingIndicatorState();
}

class _WorkingIndicatorState extends State<WorkingIndicator>
    with SingleTickerProviderStateMixin {
  /// Repaints the puzzle on every frame. What it shows comes from [_clock].
  late final _frames = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  )..repeat();

  @override
  void dispose() {
    _frames.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final modelName = widget.model == null
        ? null
        : formatModelName(widget.model!);
    final effort = widget.effort?.trim() ?? '';
    final effortLabel = effort.isEmpty ? null : effort;

    // A side of the puzzle: the text there, if there is any, set against
    // the puzzle. Its label is not part of the conversation's text.
    Widget side(String? text, Alignment alignment) => Expanded(
      child: text == null
          ? const SizedBox()
          : Align(
              alignment: alignment,
              child: SelectionContainer.disabled(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.tertiary.withValues(alpha: 0.88),
                    fontWeight: FontWeight.w500,
                    fontSize: 11.5,
                    height: 1.2,
                    letterSpacing: 0.2,
                  ),
                ),
              ),
            ),
    );

    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 2),
      // The puzzle is in the middle whatever the lengths of the two texts.
      child: Row(
        children: [
          side(modelName, Alignment.centerRight),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11),
            child: RepaintBoundary(
              child: CustomPaint(
                size: const Size.square(WorkingIndicator.puzzleSize),
                painter: _PuzzlePainter(
                  frames: _frames,
                  from: colors.tertiary,
                  to: colors.primary,
                ),
              ),
            ),
          ),
          side(effortLabel, Alignment.centerLeft),
        ],
      ),
    );
  }
}

/// Paints the puzzle as it is now. Each tile has the colour of the slot it
/// belongs in, and the colours run from [from] at the top left to [to] at
/// the bottom right: solved, the tiles make one even run of colour, and
/// shuffled they do not. The colours are kept soft, and a tile that is out
/// of place is dimmer still.
class _PuzzlePainter extends CustomPainter {
  _PuzzlePainter({
    required Listenable frames,
    required this.from,
    required this.to,
  }) : super(repaint: frames);

  final Color from, to;

  /// The room between two tiles, as a part of the width of the puzzle.
  static const _gap = 0.07;

  static const _white = Color(0xFFFFFFFF);

  @override
  void paint(Canvas canvas, Size size) {
    final (step, through) = _puzzle.at(_clock.elapsed);
    final gap = size.width * _gap;
    final cell = (size.width - 2 * gap) / 3;
    Offset place(int slot) =>
        Offset((slot % 3) * (cell + gap), (slot ~/ 3) * (cell + gap));

    final slide = switch (step.phase) {
      PuzzlePhase.solve => Curves.easeInOutCubic.transform(through),
      _ => Curves.easeInOut.transform(through),
    };
    // When it is solved a light runs over it once, from the top left to
    // the bottom right, and each tile swells a little as it is passed.
    final light = step.phase == PuzzlePhase.solved
        ? -0.35 + 1.7 * min(through / 0.55, 1.0)
        : null;

    for (final (slot, tile) in step.board.indexed) {
      if (tile == 0) continue;
      final home = tile - 1;
      var at = place(slot);
      var placed = slot == home ? 1.0 : 0.0;
      if (slot == step.from) {
        at = Offset.lerp(at, place(step.to), slide)!;
        placed = step.to == home ? slide : placed * (1 - slide);
      }

      var color = Color.lerp(from, to, (home % 3 + home ~/ 3) / 3)!;
      var swell = 0.0;
      if (light != null) {
        final away = (slot % 3 + slot ~/ 3) / 4 - light;
        final lit = exp(-away * away / (2 * 0.16 * 0.16));
        color = Color.lerp(color, _white, 0.3 * lit)!;
        swell = 0.09 * cell * lit;
      }
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          (at & Size.square(cell)).inflate(swell),
          Radius.circular(cell * 0.24),
        ),
        Paint()..color = color.withValues(alpha: 0.28 + 0.4 * placed),
      );
    }
  }

  @override
  bool shouldRepaint(_PuzzlePainter old) => from != old.from || to != old.to;
}

/// Turns a Claude model id such as `claude-opus-5-5` or
/// `claude-sonnet-4-5-20250929` into a short readable name like `Opus 5.5`.
String formatModelName(String model) {
  var id = model.trim();
  if (id.isEmpty) return id;

  String? contextTag;
  final bracket = RegExp(r'\[([^\]]+)\]$').firstMatch(id);
  if (bracket != null) {
    contextTag = bracket.group(1)!.toUpperCase();
    id = id.substring(0, bracket.start);
  }

  // Strip provider prefixes (Bedrock/Vertex) and version or date suffixes.
  id = id.replaceFirst(RegExp(r'^(?:[a-z]+\.)?anthropic\.'), '');
  id = id.replaceFirst(RegExp(r'-v\d+(?::\d+)?$'), '');
  id = id.replaceFirst(RegExp(r'[-@]\d{8}$'), '');

  String capitalize(String word) =>
      word.isEmpty ? word : '${word[0].toUpperCase()}${word.substring(1)}';

  String versioned(String family, String major, String? minor) =>
      '${capitalize(family)} $major${minor == null ? '' : '.$minor'}';

  id = id.toLowerCase();
  String? formatted;
  final modern = RegExp(r'^claude-([a-z]+)-(\d+)(?:-(\d+))?$').firstMatch(id);
  final legacy = RegExp(r'^claude-(\d+)(?:-(\d+))?-([a-z]+)$').firstMatch(id);
  if (modern != null) {
    formatted = versioned(modern[1]!, modern[2]!, modern[3]);
  } else if (legacy != null) {
    formatted = versioned(legacy[3]!, legacy[1]!, legacy[2]);
  } else if (RegExp(r'^(opus|sonnet|haiku|fable)$').hasMatch(id)) {
    formatted = capitalize(id);
  }

  final name = formatted ?? model.trim();
  return contextTag == null ? name : '$name ($contextTag)';
}
