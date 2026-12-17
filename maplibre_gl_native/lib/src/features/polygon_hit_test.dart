import 'dart:math' as math;

/// Tells whether a polygon that a rendered-features query found around a
/// touch is really under the finger.
///
/// MapLibre Native tests each ring of a polygon on its own, so a box inside a
/// hole still finds the polygon through its outer ring (maplibre-native#4783).
/// This is the check of `PolygonHitTest.java` on Android and
/// `PolygonHitTest.swift` on iOS, with the same cases: a touch in a hole
/// counts only near a ring edge.
///
/// The math runs in Web Mercator world coordinates at the camera zoom, where
/// one unit is one logical pixel on screen, so ring edges compare directly
/// with the touch tolerance. With pitch the tolerance is approximate.
final class PolygonHitTest {
  /// A touch at [lng], [lat] with the camera at [zoom]. The longitude is
  /// wrapped into [-180, 180), as feature geometries are.
  PolygonHitTest(double lng, double lat, double zoom)
    : _worldSize = 512 * math.pow(2, zoom).toDouble() {
    final touch = _toWorld(_wrap(lng), lat);
    _touchX = touch.$1;
    _touchY = touch.$2;
  }

  static const _maxLatitude = 85.0511287798066;

  final double _worldSize;
  late final double _touchX;
  late final double _touchY;

  /// Whether the GeoJSON [feature], found for a square of half side
  /// [radius] around the touch, counts as hit.
  bool keeps(Map<String, dynamic> feature, double radius) =>
      keepsPolygons(polygonsOf(feature['geometry']), radius);

  /// Whether a geometry made of [polygons], each a list of rings with the
  /// outer one first and each point `[lng, lat]`, counts as hit. Only a touch
  /// in a hole is checked again: it counts when a ring edge, outer or hole,
  /// is within [radius]. Anything else stays as MapLibre found it.
  bool keepsPolygons(List<List<List<List<double>>>> polygons, double radius) {
    if (!polygons.any((polygon) => polygon.length > 1)) return true;

    final projected = <List<(double, double)>>[];
    var inHole = false;
    for (final polygon in polygons) {
      var containing = 0;
      for (final ring in polygon) {
        final world = [for (final p in ring) _toWorld(p[0], p[1])];
        projected.add(world);
        if (_contains(world)) containing++;
      }
      // Even-odd over the rings of one polygon: odd is its filled area, even
      // and not zero a hole.
      if (containing.isOdd) return true;
      if (containing > 0) inHole = true;
    }
    if (!inHole) return true;

    final radiusSquared = radius * radius;
    for (final ring in projected) {
      for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
        if (_distanceSquared(ring[j], ring[i]) <= radiusSquared) return true;
      }
    }
    return false;
  }

  /// The polygons of a GeoJSON geometry: one for a Polygon, each of a
  /// MultiPolygon, none for anything else.
  static List<List<List<List<double>>>> polygonsOf(Object? geometry) {
    if (geometry is! Map) return const [];
    final coordinates = geometry['coordinates'];
    final polygons = switch (geometry['type']) {
      'Polygon' => [_polygon(coordinates)],
      'MultiPolygon' when coordinates is List => [
        for (final polygon in coordinates) _polygon(polygon),
      ],
      _ => const <Null>[],
    };
    // A malformed geometry stays as MapLibre found it.
    if (polygons.contains(null)) return const [];
    return [for (final polygon in polygons) polygon!];
  }

  static List<List<List<double>>>? _polygon(Object? rings) {
    if (rings is! List) return null;
    final result = <List<List<double>>>[];
    for (final ring in rings) {
      if (ring is! List) return null;
      final points = <List<double>>[];
      for (final point in ring) {
        if (point case [final num lng, final num lat, ...]) {
          points.add([lng.toDouble(), lat.toDouble()]);
        } else {
          return null;
        }
      }
      result.add(points);
    }
    return result;
  }

  static double _wrap(double lng) {
    var shifted = (lng + 180) % 360;
    if (shifted < 0) shifted += 360;
    return shifted - 180;
  }

  (double, double) _toWorld(double lng, double lat) {
    final clamped = lat.clamp(-_maxLatitude, _maxLatitude);
    final sin = math.sin(clamped * math.pi / 180);
    final x = (lng + 180) / 360 * _worldSize;
    final y =
        (0.5 - math.log((1 + sin) / (1 - sin)) / (4 * math.pi)) * _worldSize;
    return (x, y);
  }

  bool _contains(List<(double, double)> ring) {
    var inside = false;
    for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
      final (ax, ay) = ring[i];
      final (bx, by) = ring[j];
      if ((ay > _touchY) != (by > _touchY) &&
          _touchX < (bx - ax) * (_touchY - ay) / (by - ay) + ax) {
        inside = !inside;
      }
    }
    return inside;
  }

  double _distanceSquared((double, double) a, (double, double) b) {
    final (ax, ay) = a;
    final dx = b.$1 - ax;
    final dy = b.$2 - ay;
    final lengthSquared = dx * dx + dy * dy;
    final t = lengthSquared == 0
        ? 0.0
        : (((_touchX - ax) * dx + (_touchY - ay) * dy) / lengthSquared).clamp(
            0.0,
            1.0,
          );
    final ex = ax + t * dx - _touchX;
    final ey = ay + t * dy - _touchY;
    return ex * ex + ey * ey;
  }
}
