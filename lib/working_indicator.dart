import 'dart:math';

import 'package:material_ui/material_ui.dart';

/// Shows that Claude is at work: a luminous horizontal wave spanning two thirds
/// of the conversation box, with the name and effort of the model set inline
/// along the same line.
class WorkingIndicator extends StatefulWidget {
  const WorkingIndicator({super.key, this.model, this.effort});

  /// The id of the model answering the current turn, such as `claude-opus-5-5`.
  final String? model;

  /// The effort level applied to the current turn, such as `medium` or `high`.
  final String? effort;

  @override
  State<WorkingIndicator> createState() => _WorkingIndicatorState();
}

class _WorkingIndicatorState extends State<WorkingIndicator>
    with SingleTickerProviderStateMixin {
  /// Repaints the wave on every frame. The phase comes from [_clock].
  late final _frames = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  )..repeat();

  /// The label and the room around it, which the wave leaves a gap for.
  final _labelKey = GlobalKey();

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
    final hasLabel = modelName != null || effortLabel != null;

    final wave = Positioned.fill(
      child: CustomPaint(
        painter: _WorkingIndicatorPainter(
          frames: _frames,
          color: colors.tertiary,
          label: hasLabel ? _labelKey : null,
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 2),
      child: FractionallySizedBox(
        widthFactor: 2 / 3,
        child: SizedBox(
          height: 18,
          child: Stack(
            alignment: Alignment.center,
            children: [
              wave,
              if (hasLabel)
                // The label is in the middle and takes at most 65% of the
                // width, which leaves room for the wave at both its sides.
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Spacer(flex: 7),
                    Flexible(
                      flex: 26,
                      child: Padding(
                        key: _labelKey,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        // Its label is not part of the conversation's text.
                        child: SelectionContainer.disabled(
                          child: Text.rich(
                            TextSpan(
                              children: [
                                if (modelName != null)
                                  TextSpan(
                                    text: modelName,
                                    style: TextStyle(
                                      color: colors.tertiary.withValues(
                                        alpha: 0.88,
                                      ),
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                if (modelName != null && effortLabel != null)
                                  TextSpan(
                                    text: '  ·  ',
                                    style: TextStyle(
                                      color: colors.onSurfaceVariant.withValues(
                                        alpha: 0.6,
                                      ),
                                    ),
                                  ),
                                if (effortLabel != null)
                                  TextSpan(
                                    text: effortLabel,
                                    style: TextStyle(
                                      color: colors.tertiary.withValues(
                                        alpha: 0.88,
                                      ),
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              height: 1.2,
                              letterSpacing: 0.2,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const Spacer(flex: 7),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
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

  String? formatted;
  final modern = RegExp(r'^claude-([a-z]+)-(\d+)(?:-(\d+))?$')
      .firstMatch(id.toLowerCase());
  if (modern != null) {
    final family = capitalize(modern.group(1)!);
    final major = modern.group(2)!;
    final minor = modern.group(3);
    formatted = minor == null ? '$family $major' : '$family $major.$minor';
  } else {
    final legacy = RegExp(r'^claude-(\d+)(?:-(\d+))?-([a-z]+)$')
        .firstMatch(id.toLowerCase());
    if (legacy != null) {
      final major = legacy.group(1)!;
      final minor = legacy.group(2);
      final family = capitalize(legacy.group(3)!);
      formatted = minor == null ? '$family $major' : '$family $major.$minor';
    } else if (RegExp(r'^(opus|sonnet|haiku|fable)$')
        .hasMatch(id.toLowerCase())) {
      formatted = capitalize(id.toLowerCase());
    }
  }

  final name = formatted ?? model.trim();
  return contextTag == null ? name : '$name ($contextTag)';
}

/// Tells the time for every indicator. The indicator moves to a new row of
/// the list each time Claude says or does something more, and is made anew
/// there: a wave that started over each time would be seen to jump.
final _clock = Stopwatch()..start();

class _WorkingIndicatorPainter extends CustomPainter {
  _WorkingIndicatorPainter({
    required Listenable frames,
    required this.color,
    this.label,
  }) : super(repaint: frames);

  final Color color;

  /// The label in the middle of the wave, if there is one. It has been laid
  /// out by the time the wave is painted, so how wide it is can be asked.
  final GlobalKey? label;

  /// One full seamless cycle of the harmonic wave and its gliding highlight.
  static const _period = Duration(milliseconds: 7000);

  /// Samples along the width of the wave.
  static const _samples = 72;

  /// Stops used to build the smooth horizontal shimmer gradient.
  static const _gradientStops = 12;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final box = label?.currentContext?.findRenderObject();
    final gap = box is RenderBox && box.hasSize
        ? min(box.size.width, size.width)
        : 0.0;
    if (gap == 0) {
      _paintArm(canvas, size, 0, size.width);
    } else {
      // One wave runs under the label, and is drawn at each side of it.
      final arm = (size.width - gap) / 2;
      _paintArm(canvas, size, 0, arm);
      _paintArm(canvas, size, size.width - arm, size.width);
    }
  }

  /// Paints the wave from [left] to [right] of the whole, which is [whole]
  /// in size. The wave is flat at both ends of what is painted, and is
  /// otherwise as it would be there were the whole painted at once.
  void _paintArm(Canvas canvas, Size whole, double left, double right) {
    if (right <= left) return;
    final size = Size(right - left, whole.height);
    final from = left / whole.width;
    final to = right / whole.width;
    canvas.save();
    canvas.translate(left, 0);

    final phase =
        (_clock.elapsedMicroseconds % _period.inMicroseconds) /
        _period.inMicroseconds;
    final midY = size.height / 2;
    final bounds = Offset.zero & size;
    final clear = color.withValues(alpha: 0);
    final hot = Color.lerp(color, const Color(0xFFFFFFFF), 0.55)!;

    // A faint horizontal axis that anchors the wave and fades to both ends.
    canvas.drawLine(
      Offset(0, midY),
      Offset(size.width, midY),
      Paint()
        ..strokeWidth = 1.0
        ..shader = LinearGradient(
          colors: [clear, color.withValues(alpha: 0.14), clear],
          stops: const [0.0, 0.5, 1.0],
        ).createShader(bounds),
    );

    // Two interwoven low-amplitude waves, smoothly tapered to flat at both
    // ends of this segment while sharing continuous global wave phase.
    final primary = Path();
    final echo = Path();
    final maxAmp = size.height * 0.26;
    final echoAmp = size.height * 0.19;
    final breath = 0.72 + 0.28 * sin(2 * pi * phase);

    for (var i = 0; i <= _samples; i++) {
      final u = i / _samples;
      final t = from + (to - from) * u;
      final x = u * size.width;
      final s = sin(pi * u);
      final envelope = s * s;

      final y1 =
          midY +
          envelope *
              maxAmp *
              (0.68 * sin(2 * pi * (2.6 * t - 2.0 * phase)) +
                  0.32 * sin(2 * pi * (4.0 * t + 1.0 * phase)));
      final y2 =
          midY +
          envelope *
              echoAmp *
              breath *
              sin(2 * pi * (3.0 * t + 1.0 * phase + 0.35));

      if (i == 0) {
        primary.moveTo(x, y1);
        echo.moveTo(x, y2);
      } else {
        primary.lineTo(x, y1);
        echo.lineTo(x, y2);
      }
    }

    // The luminous crest glides smoothly back and forth across the full 0..1
    // indicator span.
    final crest = 0.5 + 0.36 * sin(2 * pi * phase);

    Shader shimmerShader({
      required double baseAlpha,
      required double peakAlpha,
    }) {
      final colors = <Color>[];
      final stops = <double>[];
      for (var i = 0; i <= _gradientStops; i++) {
        final u = i / _gradientStops;
        final t = from + (to - from) * u;
        final edge = pow(sin(pi * u), 0.75).toDouble();
        final dist = t - crest;
        final highlight = exp(-(dist * dist) / (2 * 0.14 * 0.14));
        final tone = Color.lerp(color, hot, highlight)!;
        final alpha = edge * (baseAlpha + (peakAlpha - baseAlpha) * highlight);
        colors.add(tone.withValues(alpha: alpha));
        stops.add(u);
      }
      return LinearGradient(colors: colors, stops: stops).createShader(bounds);
    }

    // Soft echo strand behind the primary filament.
    canvas.drawPath(
      echo,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..shader = LinearGradient(
          colors: [
            clear,
            color.withValues(alpha: 0.34),
            color.withValues(alpha: 0.34),
            clear,
          ],
          stops: const [0.0, 0.25, 0.75, 1.0],
        ).createShader(bounds),
    );

    // Subtle diffused glow beneath the primary wave.
    canvas.drawPath(
      primary,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5.0
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.0)
        ..shader = shimmerShader(baseAlpha: 0.12, peakAlpha: 0.30),
    );

    // Crisp primary luminous filament.
    canvas.drawPath(
      primary,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..shader = shimmerShader(baseAlpha: 0.48, peakAlpha: 0.96),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_WorkingIndicatorPainter old) =>
      color != old.color || label != old.label;
}
