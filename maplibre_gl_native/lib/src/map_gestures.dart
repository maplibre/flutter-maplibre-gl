import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart';

/// Which gestures move the camera, from the `MapLibreMap` options. Read at
/// each step, so a change applies from the next one. It notifies when
/// [doubleTapZooms] changes, which decides whether a tap waits to be told
/// from a double tap.
final class GestureFlags extends ChangeNotifier {
  bool scroll = true;
  bool zoom = true;
  bool rotate = true;
  bool tilt = true;
  bool doubleClickZoom = true;

  /// Whether a double tap zooms in.
  bool get doubleTapZooms => zoom && doubleClickZoom;

  /// Applies the gesture keys of a maplibre_gl options map.
  void apply(Map<String, dynamic> options) {
    final zoomed = doubleTapZooms;
    void set(String key, void Function(bool value) setter) {
      if (options[key] case final bool value) setter(value);
    }

    set('scrollGesturesEnabled', (v) => scroll = v);
    set('zoomGesturesEnabled', (v) => zoom = v);
    set('rotateGesturesEnabled', (v) => rotate = v);
    set('tiltGesturesEnabled', (v) => tilt = v);
    set('doubleClickZoomEnabled', (v) => doubleClickZoom = v);
    if (doubleTapZooms != zoomed) notifyListeners();
  }
}

/// Recognizes the map's gestures in Flutter and hands each step to the map's
/// native gesture recognizer as a camera delta.
///
/// Recognition stays in Flutter so the gesture arena, widgets over the map
/// and annotation dragging keep working; the native recognizer does the
/// release glide, the snap to north and the easing of discrete zooms.
class MapGestures extends StatefulWidget {
  const MapGestures({
    required this.recognizer,
    required this.flags,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.onGestureStart,
    this.onGestureEnd,
    this.featureDrag,
    super.key,
  });

  /// Makes the recognizer the steps go to, once, when the widget is first
  /// built: [GestureSink.native] for the map's own.
  final GestureSink Function() recognizer;
  final GestureFlags flags;
  final Widget child;

  /// A tap or long press at a point of the map, in logical pixels.
  final void Function(Offset point)? onTap;
  final void Function(Offset point)? onLongPress;

  /// A pointer gesture starts moving the camera, or ends, glide included.
  final VoidCallback? onGestureStart;
  final VoidCallback? onGestureEnd;

  /// Dragging annotations: when a one-finger drag starts on a draggable
  /// feature, the feature follows the finger and the map does not pan.
  final FeatureDragHooks? featureDrag;

  @override
  State<MapGestures> createState() => _MapGesturesState();
}

/// The recognizer [MapGestures] hands its steps to: the map's native one,
/// or a stand-in in tests.
abstract interface class GestureSink {
  /// The native recognizer of [map].
  factory GestureSink.native(MapHandle map) =>
      _NativeGestureSink(map.gestureRecognizerCreate());

  /// Handles one input at [timeMs], on a clock that only goes forward.
  GestureResult handle(GestureInput input, double timeMs);

  void dispose();
}

final class _NativeGestureSink implements GestureSink {
  _NativeGestureSink(this._handle);

  final GestureRecognizerHandle _handle;

  @override
  GestureResult handle(GestureInput input, double timeMs) =>
      _handle.handle(input, timeMs);

  @override
  void dispose() => _handle.dispose();
}

/// How [MapGestures] hands one-finger drags to the features under them.
final class FeatureDragHooks {
  const FeatureDragHooks({
    required this.enabled,
    required this.start,
    required this.update,
    required this.end,
  });

  /// Whether feature dragging is on now.
  final bool Function() enabled;

  /// Answers true when the drag grabbed a draggable feature at the point.
  final Future<bool> Function(Offset point) start;
  final void Function(Offset point) update;
  final void Function(Offset point) end;
}

/// What a two-finger gesture turned out to be. A vertical drag of two
/// fingers side by side tilts, as on MapLibre Android; anything else pans,
/// pinches and twists.
enum _TwoFingerMode { undecided, transform, tilt }

class _MapGesturesState extends State<MapGestures> {
  late final GestureSink _recognizer = widget.recognizer();

  /// The inputs' clock, which only goes forward.
  final _clock = Stopwatch()..start();
  double get _now => _clock.elapsedMicroseconds / 1000;

  double _lastScale = 1;
  double _lastRotation = 0;
  Offset _twoFingerTravel = Offset.zero;
  _TwoFingerMode _mode = _TwoFingerMode.undecided;
  Timer? _tickTimer;

  /// The frame callback of the next tick, cancelled if the map goes away.
  int? _frameTick;
  Offset? _doubleTapAt;

  /// Whether a gesture or its glide is moving the camera, and whether
  /// fingers are still on the map.
  var _moving = false;
  var _pointersDown = false;

  /// Whether a trackpad gesture is on, which Flutter counts as two fingers.
  var _trackpad = false;

  /// Degrees of pitch per logical pixel of a two-finger vertical drag.
  static const _tiltPerPixel = 0.25;

  /// Logical pixels of mouse wheel scrolling per zoom level: a third of a
  /// level per notch of about 50 pixels, as the C API recommends.
  static const _wheelPixelsPerLevel = 150.0;

  /// Whether the detector listens for double taps, which holds each tap
  /// back until a second one can no longer come.
  late bool _doubleTaps = widget.flags.doubleTapZooms;

  @override
  void initState() {
    super.initState();
    widget.flags.addListener(_onFlags);
  }

  @override
  void didUpdateWidget(MapGestures old) {
    super.didUpdateWidget(old);
    if (identical(old.flags, widget.flags)) return;
    old.flags.removeListener(_onFlags);
    widget.flags.addListener(_onFlags);
    _onFlags();
  }

  /// With double-tap zoom off, a tap is reported as soon as the finger
  /// lifts, as on Android and iOS.
  void _onFlags() {
    final doubleTaps = widget.flags.doubleTapZooms;
    if (doubleTaps != _doubleTaps) setState(() => _doubleTaps = doubleTaps);
  }

  @override
  void dispose() {
    widget.flags.removeListener(_onFlags);
    _tickTimer?.cancel();
    if (_frameTick case final id?) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(id);
    }
    _recognizer.dispose();
    super.dispose();
  }

  void _handle(GestureInput input) =>
      _schedule(_recognizer.handle(input, _now));

  /// Advances the glide or snap under way to now.
  GestureResult _tick() => _recognizer.handle(const GestureInputTick(), _now);

  /// Ticks the recognizer when its last result asks for it: on the next
  /// display frame, or at a time. Without a next tick the move is over.
  void _schedule(GestureResult result) {
    if (!mounted) return;
    switch (result.nextTick) {
      case GestureNextTick.frame:
        if (_frameTick != null) return;
        final scheduler = SchedulerBinding.instance;
        _frameTick = scheduler.scheduleFrameCallback((_) {
          _frameTick = null;
          if (mounted) _schedule(_tick());
        });
        scheduler.scheduleFrame();
      case GestureNextTick.at:
        _tickTimer?.cancel();
        final waitMs = math.max(0, result.nextTickMs - _now);
        _tickTimer = Timer(
          Duration(microseconds: (waitMs * 1000).round()),
          () {
            if (mounted) _schedule(_tick());
          },
        );
      default:
        if (_moving && !_pointersDown && _frameTick == null) {
          _moving = false;
          widget.onGestureEnd?.call();
        }
    }
  }

  void _start() {
    if (_moving) return;
    _moving = true;
    widget.onGestureStart?.call();
  }

  /// [radians] as the same turn between -pi and pi. Flutter reports a
  /// rotation as the difference of two angles that each lie in that range,
  /// so two fingers side by side, whose line points at about pi, read a
  /// slight twist as almost a whole turn.
  static double _angle(double radians) =>
      math.atan2(math.sin(radians), math.cos(radians));

  static ScreenPoint _point(Offset offset) =>
      ScreenPoint(x: offset.dx, y: offset.dy);

  /// A feature drag: pending while the hooks look for a feature under the
  /// finger, active once one was grabbed. Either way the map doesn't pan.
  Future<bool>? _dragPending;
  var _dragging = false;
  Offset? _dragPoint;

  /// Where the last pointer went down. A scale gesture starts only after the
  /// touch slop, but a feature drag grabs what is under the finger's down
  /// point, as on Android.
  Offset? _downPoint;

  void _onScaleStart(ScaleStartDetails details) {
    // The gesture starts again when a finger lifts, but the finger left after
    // a pinch goes on moving the map, as on Android: only a gesture that
    // begins with one finger drags a feature.
    final fresh = !_pointersDown;
    _pointersDown = true;
    final drag = widget.featureDrag;
    if (drag != null && fresh && details.pointerCount == 1 && drag.enabled()) {
      final start = _downPoint ?? details.localFocalPoint;
      _dragPoint = details.localFocalPoint;
      final pending = _dragPending = drag.start(start);
      unawaited(
        pending.then((grabbed) {
          if (!identical(pending, _dragPending)) return;
          _dragPending = null;
          if (!grabbed) return;
          _dragging = true;
          // The finger may have moved, or lifted, while the hooks looked.
          final point = _dragPoint;
          if (point != null) drag.update(point);
          if (!_pointersDown) _finishDrag();
        }),
      );
    }
    _lastScale = 1;
    _lastRotation = 0;
    _twoFingerTravel = Offset.zero;
    _mode = _TwoFingerMode.undecided;
  }

  void _finishDrag() {
    _dragging = false;
    final point = _dragPoint;
    if (point != null) widget.featureDrag?.end(point);
    _dragPoint = null;
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    if (_dragPending != null || _dragging) {
      if (details.pointerCount > 1) {
        // A second finger ends the drag where it is.
        _dragPending = null;
        if (_dragging) _finishDrag();
      } else {
        _dragPoint = details.localFocalPoint;
        if (_dragging) widget.featureDrag?.update(details.localFocalPoint);
        return;
      }
    }
    final flags = widget.flags;
    final twoFingers = details.pointerCount > 1;
    // A trackpad scrolls, pinches and twists, and never tilts.
    if (_trackpad) _mode = _TwoFingerMode.transform;
    if (twoFingers && _mode == _TwoFingerMode.undecided) {
      _twoFingerTravel += details.focalPointDelta;
      final pinched = (details.scale - 1).abs() > 0.05;
      final twisted = _angle(details.rotation).abs() > 0.1;
      if (pinched || twisted) {
        _mode = _TwoFingerMode.transform;
      } else if (_twoFingerTravel.distance > 16) {
        final vertical =
            _twoFingerTravel.dy.abs() > 2 * _twoFingerTravel.dx.abs();
        _mode = vertical && flags.tilt
            ? _TwoFingerMode.tilt
            : _TwoFingerMode.transform;
      } else {
        return;
      }
    }
    if (twoFingers && _mode == _TwoFingerMode.tilt) {
      _start();
      _handle(
        GestureInputDelta(
          GestureDelta(pitch: -details.focalPointDelta.dy * _tiltPerPixel),
        ),
      );
      return;
    }
    final zoom = twoFingers && flags.zoom
        ? math.log(details.scale / _lastScale) / math.ln2
        : 0.0;
    // Twisting the fingers clockwise turns the map with them, which turns
    // the camera's bearing the other way.
    final bearing = twoFingers && flags.rotate
        ? -_angle(details.rotation - _lastRotation) * 180 / math.pi
        : 0.0;
    _lastScale = details.scale;
    _lastRotation = details.rotation;
    final pan = flags.scroll ? details.focalPointDelta : Offset.zero;
    if (pan == Offset.zero && zoom == 0 && bearing == 0) return;
    _start();
    _handle(
      GestureInputDelta(
        GestureDelta(
          hasAnchor: true,
          anchor: _point(details.localFocalPoint),
          pan: _point(pan),
          zoom: zoom,
          bearing: bearing,
        ),
      ),
    );
  }

  void _onScaleEnd(ScaleEndDetails details) {
    _pointersDown = details.pointerCount > 0;
    if (_dragging) {
      _finishDrag();
      return;
    }
    // A pending lookup finishes the drag itself if it grabs something.
    if (!_moving) return;
    final fling = widget.flags.scroll && details.pointerCount == 0;
    _handle(
      GestureInputDeltaEnd(
        GestureDeltaEnd(
          hasFling: fling,
          fling: GestureFling(pan: _point(details.velocity.pixelsPerSecond)),
        ),
      ),
    );
  }

  void _onDoubleTap() {
    final at = _doubleTapAt;
    if (at == null || !widget.flags.zoom || !widget.flags.doubleClickZoom) {
      return;
    }
    _start();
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

  /// Zooms around the cursor by a mouse wheel scroll, in eased steps.
  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !widget.flags.zoom) return;
    final dy = event.scrollDelta.dy;
    if (dy == 0) return;
    // Claims the scroll, so a scrollable around the map does not scroll too.
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      _start();
      _handle(
        GestureInputDelta(
          GestureDelta(
            hasAnchor: true,
            anchor: _point(event.localPosition),
            discrete: true,
            zoom: (-dy / _wheelPixelsPerLevel).clamp(-1.0, 1.0),
          ),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (event) => _downPoint = event.localPosition,
    onPointerPanZoomStart: (_) => _trackpad = true,
    onPointerPanZoomEnd: (_) => _trackpad = false,
    onPointerSignal: _onPointerSignal,
    child: _detector(),
  );

  Widget _detector() => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onScaleStart: _onScaleStart,
    onScaleUpdate: _onScaleUpdate,
    onScaleEnd: _onScaleEnd,
    onTapUp: widget.onTap == null
        ? null
        : (details) => widget.onTap!(details.localPosition),
    onLongPressStart: widget.onLongPress == null
        ? null
        : (details) => widget.onLongPress!(details.localPosition),
    onDoubleTapDown: _doubleTaps
        ? (details) => _doubleTapAt = details.localPosition
        : null,
    onDoubleTap: _doubleTaps ? _onDoubleTap : null,
    child: widget.child,
  );
}
