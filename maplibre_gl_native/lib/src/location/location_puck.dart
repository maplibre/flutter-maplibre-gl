import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:maplibre_gl_native/src/location/user_location.dart';
import 'package:maplibre_gl_native/src/map_host.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// The user-location puck, drawn by Flutter over the map: the accuracy
/// circle, the dot, and the pulse when the style turns it on. In compass
/// render mode an arrow points along the device's compass, or along the
/// bearing of the location without one; in GPS mode a navigation arrow
/// takes the place of the dot. It follows the camera of each frame on
/// screen.
class LocationPuck extends StatefulWidget {
  const LocationPuck({
    required this.state,
    required this.camera,
    required this.view,
    super.key,
  });

  final UserLocationState state;

  /// The camera of the frame on screen; null before the first one.
  final ValueListenable<mln.Camera?> camera;

  /// The view of the frame on screen.
  final ViewConverter Function() view;

  @override
  State<LocationPuck> createState() => _LocationPuckState();
}

class _LocationPuckState extends State<LocationPuck>
    with TickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2300),
  );

  /// Repaints each frame while the puck glides to a new location.
  late final Ticker _glide = createTicker((_) {
    if (!widget.state.gliding) _glide.stop();
    _glideFrame.value++;
  });
  final ValueNotifier<int> _glideFrame = ValueNotifier(0);

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_sync);
    _sync();
  }

  @override
  void dispose() {
    widget.state.removeListener(_sync);
    _glide.dispose();
    _glideFrame.dispose();
    _pulse.dispose();
    super.dispose();
  }

  void _sync() {
    final state = widget.state;
    final on = state.enabled && state.style.pulseEnabled;
    if (on && !_pulse.isAnimating) {
      _pulse.repeat();
    } else if (!on && _pulse.isAnimating) {
      _pulse.stop();
    }
    if (state.gliding && !_glide.isActive) _glide.start();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: AnimatedBuilder(
      animation: Listenable.merge([
        widget.state,
        widget.camera,
        _pulse,
        _glideFrame,
      ]),
      builder: (context, _) {
        final location = widget.state.shown;
        final camera = widget.camera.value;
        if (location == null || camera == null) return const SizedBox.expand();
        final view = widget.view();
        final position = mln.LatLng(
          latitude: location.position.latitude,
          longitude: location.position.longitude,
        );
        final point = view.pointOf(position);
        final metersPerPixel = view.metersPerPixelAtLatitude(
          location.position.latitude,
        );
        return CustomPaint(
          size: Size.infinite,
          painter: _PuckPainter(
            center: Offset(point.x, point.y),
            accuracyRadius: switch (location.horizontalAccuracy) {
              final double meters when metersPerPixel > 0 =>
                meters / metersPerPixel,
              _ => 0,
            },
            // The arrow points along the bearing as the map shows it. In
            // normal mode the puck has none, as on Android and iOS.
            arrowAngle: switch ((
              widget.state.renderMode,
              widget.state.bearingOf(location),
            )) {
              (MyLocationRenderMode.normal, _) => null,
              (_, final double bearing) =>
                (bearing - camera.bearing) * math.pi / 180,
              (_, null) => null,
            },
            gps: widget.state.renderMode == MyLocationRenderMode.gps,
            style: widget.state.style,
            pulse: widget.state.style.pulseEnabled ? _pulse.value : null,
          ),
        );
      },
    ),
  );
}

class _PuckPainter extends CustomPainter {
  _PuckPainter({
    required this.center,
    required this.accuracyRadius,
    required this.arrowAngle,
    required this.gps,
    required this.style,
    required this.pulse,
  });

  final Offset center;

  /// The radius of the accuracy circle in logical pixels, 0 for none.
  final double accuracyRadius;

  /// Radians clockwise from screen up, or null without a bearing.
  final double? arrowAngle;

  /// Whether to draw the navigation arrow in place of the dot.
  final bool gps;
  final PuckStyle style;

  /// The pulse's progress from 0 to 1, or null without a pulse.
  final double? pulse;

  static const _blue = Color(0xFF1E88E5);
  static const _dotRadius = 7.0;
  static const _border = 3.0;

  Color get _fill => style.fillColor ?? _blue;

  @override
  void paint(Canvas canvas, Size size) {
    if (style.accuracyCircleEnabled && accuracyRadius > _dotRadius) {
      final color = style.accuracyColor ?? _fill;
      canvas
        ..drawCircle(
          center,
          accuracyRadius,
          Paint()..color = color.withValues(alpha: 0.15),
        )
        ..drawCircle(
          center,
          accuracyRadius,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1
            ..color = color.withValues(alpha: 0.4),
        );
    }
    if (pulse case final progress?) {
      final color = style.pulseColor ?? _fill;
      canvas.drawCircle(
        center,
        _dotRadius + progress * 4 * _dotRadius,
        Paint()..color = color.withValues(alpha: 0.5 * (1 - progress)),
      );
    }
    final angle = arrowAngle;
    if (gps) {
      _drawNavigationArrow(canvas, angle ?? 0);
      return;
    }
    if (angle != null) _drawBearing(canvas, angle);
    canvas
      ..drawCircle(
        center + const Offset(0, 1),
        _dotRadius + _border + 1,
        Paint()
          ..color = const Color(0x33000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
      )
      ..drawCircle(
        center,
        _dotRadius + _border,
        Paint()..color = const Color(0xFFFFFFFF),
      )
      ..drawCircle(center, _dotRadius, Paint()..color = _fill);
  }

  /// A chevron just outside the dot, along the bearing.
  void _drawBearing(Canvas canvas, double angle) {
    const tip = _dotRadius + _border + 9;
    const base = _dotRadius + _border + 1;
    final path = Path()
      ..moveTo(0, -tip)
      ..lineTo(6, -base)
      ..lineTo(-6, -base)
      ..close();
    canvas
      ..save()
      ..translate(center.dx, center.dy)
      ..rotate(angle)
      ..drawPath(path, Paint()..color = style.bearingColor ?? _fill)
      ..restore();
  }

  /// An arrow head in place of the dot, as Android draws in GPS mode.
  void _drawNavigationArrow(Canvas canvas, double angle) {
    final path = Path()
      ..moveTo(0, -14)
      ..lineTo(10, 10)
      ..lineTo(0, 4)
      ..lineTo(-10, 10)
      ..close();
    canvas
      ..save()
      ..translate(center.dx, center.dy)
      ..rotate(angle)
      ..drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = _border
          ..strokeJoin = StrokeJoin.round
          ..color = const Color(0xFFFFFFFF),
      )
      ..drawPath(path, Paint()..color = _fill)
      ..restore();
  }

  @override
  bool shouldRepaint(_PuckPainter old) =>
      old.center != center ||
      old.accuracyRadius != accuracyRadius ||
      old.arrowAngle != arrowAngle ||
      old.gps != gps ||
      old.style != style ||
      old.pulse != pulse;
}
