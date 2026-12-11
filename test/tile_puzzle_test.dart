import 'package:flutter_test/flutter_test.dart';
import 'package:tncode/tile_puzzle.dart';

void main() {
  final loop = PuzzleLoop();

  test('every slide takes a tile to the empty slot beside it', () {
    for (final (i, step) in loop.steps.indexed) {
      final next = loop.steps[(i + 1) % loop.steps.length];
      expect(
        step.start + step.length,
        i + 1 == loop.steps.length ? loop.length : next.start,
      );
      final after = [...step.board];
      if (step.from >= 0) {
        expect(step.board[step.to], 0);
        expect(step.board[step.from], isNot(0));
        expect(PuzzleLoop.neighbours(step.from), contains(step.to));
        after[step.to] = after[step.from];
        after[step.from] = 0;
      }
      // The loop goes on from where the step left it, at its end as well.
      expect(next.board, after);
    }
  });

  test('each round is shuffled well and then solved', () {
    final phases = PuzzlePhase.values;
    var rounds = 0;
    for (final (i, step) in loop.steps.indexed) {
      final last = loop.steps[(i - 1) % loop.steps.length];
      // The phases come in their order.
      if (step.phase != last.phase) {
        expect(step.phase, phases[(last.phase.index + 1) % phases.length]);
      }
      switch (step.phase) {
        case PuzzlePhase.pause:
          expect(PuzzleLoop.inPlace(step.board), lessThan(3));
        case PuzzlePhase.solved:
          expect(step.board, PuzzleLoop.solved);
          rounds++;
        default:
          expect(step.from, isNot(-1));
      }
    }
    expect(rounds, 6);
  });

  test('tells the step at a time, and starts over at its end', () {
    final (first, start) = loop.at(Duration.zero);
    expect(first, same(loop.steps.first));
    expect(start, 0);

    final third = loop.steps[2];
    final (step, through) = loop.at(
      loop.length + third.start + third.length * 0.25,
    );
    expect(step, same(third));
    expect(through, closeTo(0.25, 0.001));
  });
}
