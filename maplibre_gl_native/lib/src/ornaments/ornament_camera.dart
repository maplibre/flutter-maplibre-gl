import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// The camera state the ornaments read: what the map currently shows.
@immutable
class OrnamentCamera {
  const OrnamentCamera({
    this.bearing = 0,
    this.zoom = 0,
    this.latitude = 0,
  });

  /// Degrees clockwise from north.
  final double bearing;

  final double zoom;

  /// Latitude of the map center, in degrees.
  final double latitude;

  /// Equatorial circumference of the Web Mercator sphere, in meters.
  static const double _earthCircumference = 2 * math.pi * 6378137;

  /// MapLibre tile size, in logical pixels.
  static const _tileSize = 512;

  /// Ground distance covered by one logical pixel at the map center.
  double get metersPerPixel {
    final latitudeRadians =
        latitude.clamp(-85.051129, 85.051129) * math.pi / 180;
    return _earthCircumference *
        math.cos(latitudeRadians) /
        (_tileSize * math.pow(2, zoom));
  }

  @override
  bool operator ==(Object other) =>
      other is OrnamentCamera &&
      other.bearing == bearing &&
      other.zoom == zoom &&
      other.latitude == latitude;

  @override
  int get hashCode => Object.hash(bearing, zoom, latitude);

  @override
  String toString() =>
      'OrnamentCamera(bearing: $bearing, zoom: $zoom, latitude: $latitude)';
}
