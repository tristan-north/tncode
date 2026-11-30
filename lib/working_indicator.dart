import 'dart:math';

import 'package:material_ui/material_ui.dart';

/// Shows that Claude is at work: two lights that chase each other around a
/// figure of eight, each with a tail that fades.
class WorkingIndicator extends StatefulWidget {
  const WorkingIndicator({super.key});

  @override
  State<WorkingIndicator> createState() => _WorkingIndicatorState();
}

class _WorkingIndicatorState extends State<WorkingIndicator>
    with SingleTickerProviderStateMixin {
  /// Has the lights drawn anew on every frame. Where they are comes from
  /// [_clock].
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
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 2),
      child: Center(
        child: CustomPaint(
          size: const Size(120, 10),
          painter: _WorkingIndicatorPainter(
            frames: _frames,
            color: Theme.of(context).colorScheme.tertiary,
          ),
        ),
      ),
    );
  }
}

/// Tells the time for every indicator. The indicator moves to a new row of
/// the list each time Claude says or does something more, and is made anew
/// there: lights that started over each time would be seen to jump.
final _clock = Stopwatch()..start();

class _WorkingIndicatorPainter extends CustomPainter {
  _WorkingIndicatorPainter({required Listenable frames, required this.color})
    : super(repaint: frames);

  final Color color;

  /// How long the lights take to go once around the figure.
  static const _period = Duration(milliseconds: 3000);

  static const _lights = 2;

  /// How much of the figure a tail takes, and how many dots it is made of.
  static const _tail = 0.3;
  static const _dots = 48;
  static const _radius = 2.0;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    final turn =
        _clock.elapsedMicroseconds %
        _period.inMicroseconds /
        _period.inMicroseconds;
    final middle = size.center(Offset.zero);
    final across = size.width / 2 - _radius;
    final up = size.height / 2 - _radius;
    for (var light = 0; light < _lights; light++) {
      // From the end of the tail to the head, which is drawn last and so
      // lies over what it crosses.
      for (var dot = _dots; dot >= 0; dot--) {
        final behind = dot / _dots;
        final at = 2 * pi * (turn + light / _lights - behind * _tail);
        final strength = 1 - behind;
        paint.color = color.withValues(alpha: 0.9 * strength * strength);
        canvas.drawCircle(
          middle + Offset(across * sin(at), up * sin(2 * at)),
          _radius * (0.35 + 0.65 * strength),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_WorkingIndicatorPainter old) => color != old.color;
}
