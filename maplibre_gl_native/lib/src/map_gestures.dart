import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart';

/// Recognizes the map's gestures in Flutter and hands each step to the map's
/// native gesture recognizer as a camera delta.
///
/// Recognition stays in Flutter so the gesture arena, widgets over the map
/// and annotation dragging keep working; the native recognizer does the
/// release glide, the snap to north and the easing of discrete zooms.
///
/// Spike scope: one-finger pan, pinch zoom and twist rotation, double tap
/// zoom. The gesture flags of `MapLibreMap` and tilt come later.
class MapGestures extends StatefulWidget {
  const MapGestures({required this.map, required this.child, super.key});

  final MapHandle map;
  final Widget child;

  @override
  State<MapGestures> createState() => _MapGesturesState();
}

class _MapGesturesState extends State<MapGestures> {
  late final GestureRecognizerHandle _recognizer = widget.map
      .gestureRecognizerCreate();

  /// The inputs' clock, which only goes forward.
  final _clock = Stopwatch()..start();
  double get _now => _clock.elapsedMicroseconds / 1000;

  double _lastScale = 1;
  double _lastRotation = 0;
  Timer? _tickTimer;
  var _frameTickScheduled = false;
  Offset? _doubleTapAt;

  @override
  void dispose() {
    _tickTimer?.cancel();
    _recognizer.release();
    super.dispose();
  }

  void _handle(GestureInput input) =>
      _schedule(_recognizer.handle(input, _now));

  /// Ticks the recognizer when its last result asks for it: on the next
  /// display frame, or at a time.
  void _schedule(GestureResult result) {
    if (!mounted) return;
    switch (result.nextTick) {
      case GestureNextTick.frame:
        if (_frameTickScheduled) return;
        _frameTickScheduled = true;
        SchedulerBinding.instance
          ..scheduleFrameCallback((_) {
            _frameTickScheduled = false;
            if (mounted) _schedule(_recognizer.tick(_now));
          })
          ..scheduleFrame();
      case GestureNextTick.at:
        _tickTimer?.cancel();
        final waitMs = math.max(0, result.nextTickMs - _now);
        _tickTimer = Timer(
          Duration(microseconds: (waitMs * 1000).round()),
          () {
            if (mounted) _schedule(_recognizer.tick(_now));
          },
        );
    }
  }

  static ScreenPoint _point(Offset offset) =>
      ScreenPoint(x: offset.dx, y: offset.dy);

  void _onScaleStart(ScaleStartDetails details) {
    _lastScale = 1;
    _lastRotation = 0;
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    final zoom = details.pointerCount > 1
        ? math.log(details.scale / _lastScale) / math.ln2
        : 0.0;
    // Twisting the fingers clockwise turns the map with them, which turns
    // the camera's bearing the other way.
    final bearing = details.pointerCount > 1
        ? -(details.rotation - _lastRotation) * 180 / math.pi
        : 0.0;
    _lastScale = details.scale;
    _lastRotation = details.rotation;
    _handle(
      GestureInputDelta(
        GestureDelta(
          hasAnchor: true,
          anchor: _point(details.localFocalPoint),
          pan: _point(details.focalPointDelta),
          zoom: zoom,
          bearing: bearing,
        ),
      ),
    );
  }

  void _onScaleEnd(ScaleEndDetails details) {
    final velocity = details.velocity.pixelsPerSecond;
    _handle(
      GestureInputDeltaEnd(
        GestureDeltaEnd(
          hasFling: details.pointerCount == 0,
          fling: GestureFling(pan: _point(velocity)),
        ),
      ),
    );
  }

  void _onDoubleTap() {
    final at = _doubleTapAt;
    if (at == null) return;
    _handle(
      GestureInputDelta(
        GestureDelta(
          hasAnchor: true,
          anchor: _point(at),
          discrete: true,
          zoom: 1,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onScaleStart: _onScaleStart,
    onScaleUpdate: _onScaleUpdate,
    onScaleEnd: _onScaleEnd,
    onDoubleTapDown: (details) => _doubleTapAt = details.localPosition,
    onDoubleTap: _onDoubleTap,
    child: widget.child,
  );
}
