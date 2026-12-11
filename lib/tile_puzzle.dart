import 'dart:math';

/// What the puzzle is doing in a stretch of its loop.
enum PuzzlePhase {
  /// A tile slides quickly, away from order.
  shuffle,

  /// Nothing moves: the shuffled tiles are looked at before they are solved.
  pause,

  /// A tile slides, towards order.
  solve,

  /// Nothing moves: every tile is where it belongs.
  solved,
}

/// One stretch of the loop of a [PuzzleLoop]: a slide of one tile, or a rest.
class PuzzleStep {
  const PuzzleStep({
    required this.start,
    required this.length,
    required this.board,
    required this.phase,
    this.from = -1,
    this.to = -1,
  });

  /// When the step starts, from the start of the loop.
  final Duration start;

  final Duration length;

  /// The tile in each of the nine slots when the step starts, row by row.
  /// Tiles are numbered from 1, and tile `n` belongs in slot `n - 1`. The
  /// slot without a tile holds 0, and belongs last.
  final List<int> board;

  final PuzzlePhase phase;

  /// The slot that the tile that slides leaves, and the one it goes to,
  /// which is empty in [board]. Both are -1 when nothing slides.
  final int from, to;
}

/// A puzzle of eight tiles that slide in a grid of three by three, shuffled
/// and solved over and over. The loop is worked out once, and what the
/// puzzle shows is then a matter of the time alone.
class PuzzleLoop {
  /// A loop of [rounds] shuffles that differ, each of them solved.
  PuzzleLoop({int seed = 11, int rounds = 6}) {
    final random = Random(seed);
    var start = Duration.zero;
    void add(
      PuzzlePhase phase,
      List<int> board,
      int milliseconds, [
      int from = -1,
      int to = -1,
    ]) {
      final length = Duration(milliseconds: milliseconds);
      steps.add(
        PuzzleStep(
          start: start,
          length: length,
          board: board,
          phase: phase,
          from: from,
          to: to,
        ),
      );
      start += length;
    }

    for (var round = 0; round < rounds; round++) {
      // The boards that a walk of the empty slot goes through, and the
      // slides between them. A walk that left the tiles nearly in order
      // would not look shuffled.
      late List<List<int>> boards;
      late List<(int, int)> slides;
      do {
        boards = [solved];
        slides = [];
        var empty = 8, last = -1;
        final count = 16 + random.nextInt(5);
        for (var i = 0; i < count; i++) {
          // Never straight back, which would undo the slide before.
          final next = [
            for (final slot in neighbours(empty))
              if (slot != last) slot,
          ];
          final from = next[random.nextInt(next.length)];
          final board = [...boards.last];
          board[empty] = board[from];
          board[from] = 0;
          boards.add(board);
          slides.add((from, empty));
          last = empty;
          empty = from;
        }
      } while (inPlace(boards.last) > 2);

      for (final (i, (from, to)) in slides.indexed) {
        add(PuzzlePhase.shuffle, boards[i], 70, from, to);
      }
      add(PuzzlePhase.pause, boards.last, 350);
      // It is solved by the same slides, backwards, and ever quicker.
      for (var i = slides.length - 1; i >= 0; i--) {
        final (from, to) = slides[i];
        final done = 1 - i / (slides.length - 1);
        add(
          PuzzlePhase.solve,
          boards[i + 1],
          (270 - 120 * done).round(),
          to,
          from,
        );
      }
      add(PuzzlePhase.solved, solved, 1300);
    }
    length = start;
  }

  /// Every tile where it belongs.
  static const solved = [1, 2, 3, 4, 5, 6, 7, 8, 0];

  /// The slots beside [slot], which a tile can slide to or from.
  static List<int> neighbours(int slot) => [
    if (slot >= 3) slot - 3,
    if (slot < 6) slot + 3,
    if (slot % 3 > 0) slot - 1,
    if (slot % 3 < 2) slot + 1,
  ];

  /// How many tiles of [board] are where they belong.
  static int inPlace(List<int> board) => [
    for (final (slot, tile) in board.indexed)
      if (tile == slot + 1) tile,
  ].length;

  final steps = <PuzzleStep>[];

  /// How long the loop takes, after which it starts over.
  late final Duration length;

  /// The step that the loop is in at [time], and how far through it, from
  /// 0 to 1.
  (PuzzleStep, double) at(Duration time) {
    final at = time.inMicroseconds % length.inMicroseconds;
    var low = 0, high = steps.length - 1;
    while (low < high) {
      final middle = (low + high + 1) ~/ 2;
      if (steps[middle].start.inMicroseconds <= at) {
        low = middle;
      } else {
        high = middle - 1;
      }
    }
    final step = steps[low];
    return (
      step,
      (at - step.start.inMicroseconds) / step.length.inMicroseconds,
    );
  }
}
