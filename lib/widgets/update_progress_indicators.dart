import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Material 3 Expressive determinate sinusoidal wavy linear progress bar with
/// rounded caps, active/inactive track gap, and end-stop dot.
class ExpressiveWavyLinearProgress extends StatefulWidget {
  const ExpressiveWavyLinearProgress({
    super.key,
    required this.value,
    this.height = 14,
    this.waveAmplitude = 2.6,
    this.wavelength = 22.0,
  });

  final double value;
  final double height;
  final double waveAmplitude;
  final double wavelength;

  @override
  State<ExpressiveWavyLinearProgress> createState() => _ExpressiveWavyLinearProgressState();
}

class _ExpressiveWavyLinearProgressState extends State<ExpressiveWavyLinearProgress>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SizedBox(
      height: widget.height,
      width: double.infinity,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (_, _) => CustomPaint(
          painter: _WavyLinearPainter(
            value: widget.value.clamp(0.0, 1.0),
            phase: _controller.value * 2 * math.pi,
            activeColor: cs.primary,
            trackColor: cs.secondaryContainer,
            amplitude: widget.waveAmplitude,
            wavelength: widget.wavelength,
          ),
        ),
      ),
    );
  }
}

class _WavyLinearPainter extends CustomPainter {
  _WavyLinearPainter({
    required this.value,
    required this.phase,
    required this.activeColor,
    required this.trackColor,
    required this.amplitude,
    required this.wavelength,
  });

  final double value;
  final double phase;
  final Color activeColor;
  final Color trackColor;
  final double amplitude;
  final double wavelength;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    const strokeWidth = 4.2;
    const gap = 8.0;
    const dotRadius = 2.4;

    final activeEndX = (size.width * value).clamp(0.0, size.width);

    // 1. Inactive straight track after gap
    final inactivePaint = Paint()
      ..color = trackColor
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    final trackStartX = (activeEndX > 0 ? activeEndX + gap : 0.0).clamp(0.0, size.width);
    if (trackStartX < size.width - dotRadius * 2) {
      canvas.drawLine(Offset(trackStartX, cy), Offset(size.width - dotRadius, cy), inactivePaint);
    }

    // End-stop dot
    canvas.drawCircle(
      Offset(size.width - dotRadius, cy),
      dotRadius,
      Paint()..color = activeColor.withAlpha(180),
    );

    // 2. Active sinusoidal wavy track
    if (activeEndX > 1.0) {
      final activePaint = Paint()
        ..color = activeColor
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;

      final path = Path();
      const step = 2.0;
      for (double x = 0; x <= activeEndX; x += step) {
        // Taper wave amplitude cleanly at both ends
        final edgeFade = math.min(1.0, math.min(x / 8.0, (activeEndX - x) / 8.0)).clamp(0.0, 1.0);
        final y = cy + math.sin((x / wavelength) * 2 * math.pi - phase) * amplitude * edgeFade;
        if (x == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(path, activePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _WavyLinearPainter old) =>
      old.value != value || old.phase != phase || old.activeColor != activeColor || old.trackColor != trackColor;
}

/// Material 3 Expressive indeterminate morphing rounded-polygon loader for
/// Checking & Installing states.
class ExpressiveMorphingLoader extends StatefulWidget {
  const ExpressiveMorphingLoader({
    super.key,
    this.size = 52,
  });

  final double size;

  @override
  State<ExpressiveMorphingLoader> createState() => _ExpressiveMorphingLoaderState();
}

class _ExpressiveMorphingLoaderState extends State<ExpressiveMorphingLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (_, _) => CustomPaint(
          painter: _MorphingPolygonPainter(
            t: _controller.value,
            fillColor: cs.primaryContainer,
            strokeColor: cs.primary,
          ),
        ),
      ),
    );
  }
}

class _MorphingPolygonPainter extends CustomPainter {
  _MorphingPolygonPainter({
    required this.t,
    required this.fillColor,
    required this.strokeColor,
  });

  final double t;
  final Color fillColor;
  final Color strokeColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final baseR = size.shortestSide * 0.38;

    // Smoothly morph lobe depth between a soft circle and a 6-lobed rounded star/flower
    final wave = (math.sin(t * 2 * math.pi) + 1) / 2;
    final lobeDepth = 0.06 + 0.16 * wave;
    const lobes = 6;
    final rotation = t * 2 * math.pi;

    final path = Path();
    const samples = 72;
    for (var i = 0; i <= samples; i++) {
      final angle = (i / samples) * 2 * math.pi;
      final r = baseR * (1.0 + lobeDepth * math.cos(lobes * angle));
      final a = angle + rotation;
      final pt = Offset(center.dx + r * math.cos(a), center.dy + r * math.sin(a));
      if (i == 0) {
        path.moveTo(pt.dx, pt.dy);
      } else {
        path.lineTo(pt.dx, pt.dy);
      }
    }
    path.close();

    canvas.drawPath(path, Paint()..color = fillColor);
    canvas.drawPath(
      path,
      Paint()
        ..color = strokeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6,
    );
  }

  @override
  bool shouldRepaint(covariant _MorphingPolygonPainter old) =>
      old.t != t || old.fillColor != fillColor || old.strokeColor != strokeColor;
}
