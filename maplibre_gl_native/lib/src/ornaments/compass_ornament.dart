import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'ornament_camera.dart';

/// Compass ornament, drawn and timed like the Android SDK compass.
///
/// The needle points to the map north. Facing north (within 1 degree), it
/// waits [hideDelay] and then fades out over [fadeDuration]; it shows again at
/// once when the map rotates. Tapping it calls [onTap], meant to reset the
/// bearing.
class CompassOrnament extends StatefulWidget {
  const CompassOrnament({super.key, required this.camera, this.onTap});

  /// Diameter, in logical pixels.
  static const size = 48.0;

  /// Time facing north before the fade starts.
  static const hideDelay = Duration(milliseconds: 500);

  static const fadeDuration = Duration(milliseconds: 500);

  /// Camera the compass follows; only bearing changes rebuild it.
  final ValueListenable<OrnamentCamera> camera;

  final VoidCallback? onTap;

  /// Whether [bearing] counts as north up, with the Android SDK tolerance.
  static bool isFacingNorth(double bearing) {
    final normalized = bearing % 360;
    return normalized <= 1 || normalized >= 359;
  }

  @override
  State<CompassOrnament> createState() => _CompassOrnamentState();
}

class _CompassOrnamentState extends State<CompassOrnament>
    with SingleTickerProviderStateMixin {
  late final AnimationController _opacity = AnimationController(
    vsync: this,
    duration: CompassOrnament.fadeDuration,
  );
  late double _bearing;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    _bearing = widget.camera.value.bearing;
    // A map that starts north up shows no compass, without a fade.
    _opacity.value = CompassOrnament.isFacingNorth(_bearing) ? 0 : 1;
    _opacity.addStatusListener((_) => setState(() {}));
    widget.camera.addListener(_onCamera);
  }

  @override
  void didUpdateWidget(CompassOrnament oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.camera != widget.camera) {
      oldWidget.camera.removeListener(_onCamera);
      widget.camera.addListener(_onCamera);
      _onCamera();
    }
  }

  @override
  void dispose() {
    widget.camera.removeListener(_onCamera);
    _hideTimer?.cancel();
    _opacity.dispose();
    super.dispose();
  }

  void _onCamera() {
    final bearing = widget.camera.value.bearing;
    if (bearing == _bearing) return;
    setState(() => _bearing = bearing);
    if (CompassOrnament.isFacingNorth(bearing)) {
      if (_opacity.value > 0 && !(_hideTimer?.isActive ?? false)) {
        _hideTimer = Timer(CompassOrnament.hideDelay, () {
          if (mounted) _opacity.reverse();
        });
      }
    } else {
      _hideTimer?.cancel();
      _opacity
        ..stop()
        ..value = 1;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Hidden or fading out: let taps through to the map.
    final hidden =
        _opacity.value == 0 || _opacity.status == AnimationStatus.reverse;
    return IgnorePointer(
      ignoring: hidden,
      child: FadeTransition(
        opacity: _opacity,
        child: Semantics(
          button: true,
          label: 'Compass. Activate to rotate the map to face north.',
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: Transform.rotate(
              // The needle points to the map north: rotate against the
              // camera bearing.
              angle: -_bearing * math.pi / 180,
              child: const CustomPaint(
                size: Size.square(CompassOrnament.size),
                painter: _CompassPainter(),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The Android SDK compass icon: a black dial with a light rim, a coral
/// north needle, a white south needle and a pivot dot.
class _CompassPainter extends CustomPainter {
  const _CompassPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final unit = size.shortestSide / CompassOrnament.size;

    canvas
      ..drawCircle(
        center,
        24 * unit,
        Paint()..color = const Color(0x4DF7F7F7),
      )
      ..drawCircle(
        center,
        21.5 * unit,
        Paint()..color = const Color(0xFF000000),
      );

    final needleLength = 12.5 * unit;
    final halfWidth = 6 * unit;
    final north = Path()
      ..moveTo(center.dx - halfWidth, center.dy)
      ..lineTo(center.dx, center.dy - needleLength)
      ..lineTo(center.dx + halfWidth, center.dy)
      ..close();
    final south = Path()
      ..moveTo(center.dx - halfWidth, center.dy)
      ..lineTo(center.dx, center.dy + needleLength)
      ..lineTo(center.dx + halfWidth, center.dy)
      ..close();
    canvas
      ..drawPath(north, Paint()..color = const Color(0xFFF67E64))
      ..drawPath(south, Paint()..color = const Color(0xFFFCFCFC))
      ..drawCircle(
        center,
        1.75 * unit,
        Paint()..color = const Color(0xFF000000),
      );
  }

  @override
  bool shouldRepaint(covariant _CompassPainter oldDelegate) => false;
}
