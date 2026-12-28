import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'ornament_camera.dart';
import 'ornament_config.dart';

/// The length and label of a scale bar.
@immutable
class ScaleBarMeasure {
  const ScaleBarMeasure(this.width, this.label);

  /// Bar width, in logical pixels.
  final double width;

  final String label;

  /// Measures the bar for [metersPerPixel] in [unit], with the MapLibre GL JS
  /// scale control rules: the longest round distance that fits in [maxWidth].
  /// Returns null when [metersPerPixel] is not a positive finite number.
  static ScaleBarMeasure? of(
    double metersPerPixel,
    ScaleBarUnit unit, {
    double maxWidth = ScaleBarOrnament.maxWidth,
  }) {
    if (!metersPerPixel.isFinite || metersPerPixel <= 0) return null;
    final maxMeters = metersPerPixel * maxWidth;
    final (maxDistance, unitLabel) = switch (unit) {
      ScaleBarUnit.metric when maxMeters >= 1000 => (maxMeters / 1000, 'km'),
      ScaleBarUnit.metric => (maxMeters, 'm'),
      ScaleBarUnit.imperial when maxMeters * _feetPerMeter > _feetPerMile => (
        maxMeters * _feetPerMeter / _feetPerMile,
        'mi',
      ),
      ScaleBarUnit.imperial => (maxMeters * _feetPerMeter, 'ft'),
      ScaleBarUnit.nautical => (maxMeters / _metersPerNauticalMile, 'nm'),
    };
    final distance = roundDistance(maxDistance);
    return ScaleBarMeasure(
      maxWidth * distance / maxDistance,
      '${_format(distance)} $unitLabel',
    );
  }

  static const _feetPerMeter = 3.2808;
  static const _feetPerMile = 5280;
  static const _metersPerNauticalMile = 1852;

  /// The largest of 1, 2, 3, 5 times a power of ten not above [value], as the
  /// GL JS scale control picks it.
  static double roundDistance(double value) {
    if (value >= 1) {
      final pow10 = math.pow(10, value.floor().toString().length - 1);
      final digit = value / pow10;
      final round = digit >= 10
          ? 10
          : digit >= 5
          ? 5
          : digit >= 3
          ? 3
          : digit >= 2
          ? 2
          : 1;
      return (pow10 * round).toDouble();
    }
    final multiplier = math.pow(10, (-math.log(value) / math.ln10).ceil());
    return (value * multiplier).round() / multiplier;
  }

  /// Formats [value] without a trailing ".0" or float noise.
  static String _format(double value) {
    if (value == value.roundToDouble()) return value.round().toString();
    return double.parse(value.toStringAsPrecision(6)).toString();
  }

  @override
  bool operator ==(Object other) =>
      other is ScaleBarMeasure && other.width == width && other.label == label;

  @override
  int get hashCode => Object.hash(width, label);
}

/// Scale bar ornament: a bracket with a round distance, sized to the ground
/// distance at the map center. Rebuilds only when the bar changes.
class ScaleBarOrnament extends StatefulWidget {
  const ScaleBarOrnament({
    super.key,
    required this.camera,
    this.unit = ScaleBarUnit.metric,
  });

  /// Widest the bar may draw, in logical pixels (the GL JS default).
  static const maxWidth = 100.0;

  static const height = 22.0;

  final ValueListenable<OrnamentCamera> camera;
  final ScaleBarUnit unit;

  @override
  State<ScaleBarOrnament> createState() => _ScaleBarOrnamentState();
}

class _ScaleBarOrnamentState extends State<ScaleBarOrnament> {
  ScaleBarMeasure? _measure;

  @override
  void initState() {
    super.initState();
    _measure = _measureNow();
    widget.camera.addListener(_onCamera);
  }

  @override
  void didUpdateWidget(ScaleBarOrnament oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.camera != widget.camera) {
      oldWidget.camera.removeListener(_onCamera);
      widget.camera.addListener(_onCamera);
    }
    _measure = _measureNow();
  }

  @override
  void dispose() {
    widget.camera.removeListener(_onCamera);
    super.dispose();
  }

  ScaleBarMeasure? _measureNow() => ScaleBarMeasure.of(
    widget.camera.value.metersPerPixel,
    widget.unit,
  );

  void _onCamera() {
    final measure = _measureNow();
    // Width changes below a tenth of a pixel are not visible.
    final current = _measure;
    if (measure == null && current == null) return;
    if (measure != null &&
        current != null &&
        measure.label == current.label &&
        (measure.width - current.width).abs() < 0.1) {
      return;
    }
    setState(() => _measure = measure);
  }

  @override
  Widget build(BuildContext context) {
    final measure = _measure;
    if (measure == null) return const SizedBox.shrink();
    return IgnorePointer(
      child: Semantics(
        label: 'Scale ${measure.label}',
        child: CustomPaint(
          size: Size(measure.width, ScaleBarOrnament.height),
          painter: _ScaleBarPainter(measure.label),
        ),
      ),
    );
  }
}

class _ScaleBarPainter extends CustomPainter {
  const _ScaleBarPainter(this.label);

  final String label;

  @override
  void paint(Canvas canvas, Size size) {
    final baseline = size.height - 1.5;
    const tickHeight = 7.0;
    final halo = Paint()
      ..color = const Color(0xB3FFFFFF)
      ..strokeWidth = 4.5
      ..strokeCap = StrokeCap.round;
    final line = Paint()
      ..color = const Color(0xE6263238)
      ..strokeWidth = 2;

    void bracket(Paint paint) {
      canvas
        ..drawLine(Offset(0, baseline), Offset(size.width, baseline), paint)
        ..drawLine(Offset(1, baseline), Offset(1, baseline - tickHeight), paint)
        ..drawLine(
          Offset(size.width - 1, baseline),
          Offset(size.width - 1, baseline - tickHeight),
          paint,
        );
    }

    bracket(halo);
    bracket(line);

    final text = TextPainter(
      text: TextSpan(
        text: label,
        style: const TextStyle(
          color: Color(0xE6263238),
          fontSize: 11,
          fontWeight: FontWeight.w600,
          shadows: [
            Shadow(color: Color(0xCCFFFFFF), blurRadius: 2),
            Shadow(color: Color(0xCCFFFFFF), blurRadius: 4),
          ],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    text.paint(
      canvas,
      Offset(
        (size.width - text.width) / 2,
        baseline - tickHeight - text.height,
      ),
    );
    text.dispose();
  }

  @override
  bool shouldRepaint(covariant _ScaleBarPainter oldDelegate) =>
      label != oldDelegate.label;
}
