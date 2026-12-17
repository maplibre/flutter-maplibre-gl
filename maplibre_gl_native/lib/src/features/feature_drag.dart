import 'dart:math' show Point;
import 'dart:ui' show Offset;

import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// The feature drag in progress, and the `onFeatureDraggedPlatform` payloads
/// it makes, with the phases and deltas of the Android backend:
///
/// - `start` where the drag starts, with origin and current at that point and
///   a zero delta;
/// - `drag` at each move, with the delta since the event before;
/// - `end` where it ends, with the delta since the last `drag`.
final class FeatureDragTracker {
  String? _id;
  var _active = false;
  late mln.LatLng _origin;
  late Offset _lastPoint;
  late mln.LatLng _previous;

  /// Whether a feature is being dragged.
  bool get dragging => _active;

  /// Starts dragging the feature [id] (its id as text, or null without one)
  /// at [point], whose position on the map
  /// is [latLng], and answers the `start` payload. Positions stay as the map
  /// gives them until the payload, so deltas don't wrap, as on Android.
  Map<String, dynamic> start(String? id, Offset point, mln.LatLng latLng) {
    _id = id;
    _active = true;
    _origin = latLng;
    _lastPoint = point;
    _previous = latLng;
    return _payload(point, latLng, 'start');
  }

  /// The `drag` payload of a move to [point], or null when no feature is
  /// dragged or the finger did not move. [latLngAt] places a screen point on
  /// the map.
  Map<String, dynamic>? update(
    Offset point,
    mln.LatLng Function(Offset) latLngAt,
  ) {
    if (!dragging || point == _lastPoint) return null;
    return _move(point, latLngAt, 'drag');
  }

  /// The `end` payload of a drag that ends at [point], or null when no
  /// feature is dragged. Ending where the last move was keeps its position,
  /// with a zero delta.
  Map<String, dynamic>? end(
    Offset point,
    mln.LatLng Function(Offset) latLngAt,
  ) {
    if (!dragging) return null;
    final payload = _move(point, latLngAt, 'end');
    _active = false;
    return payload;
  }

  /// Forgets the drag without an `end`, as when the map goes away.
  void cancel() => _active = false;

  Map<String, dynamic> _move(
    Offset point,
    mln.LatLng Function(Offset) latLngAt,
    String eventType,
  ) {
    final current = point == _lastPoint ? _previous : latLngAt(point);
    _lastPoint = point;
    return _payload(point, current, eventType);
  }

  Map<String, dynamic> _payload(
    Offset point,
    mln.LatLng current,
    String type,
  ) {
    final payload = <String, dynamic>{
      'id': _id,
      'point': Point<double>(point.dx, point.dy),
      'origin': LatLng(_origin.latitude, _origin.longitude),
      'current': LatLng(current.latitude, current.longitude),
      'delta': LatLng(
        current.latitude - _previous.latitude,
        current.longitude - _previous.longitude,
      ),
      'eventType': type,
    };
    _previous = current;
    return payload;
  }
}
