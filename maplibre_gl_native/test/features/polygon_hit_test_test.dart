import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/features/polygon_hit_test.dart';

// The cases of PolygonHitTestTest.java on Android, with the same fixtures. At
// zoom 10 one degree of longitude is about 1456 pixels at the equator, so a
// touch 0.001 degrees from an edge is about 1.5 pixels away and one 0.01
// degrees away about 15.
void main() {
  const zoom = 10.0;
  const radius = 8.0;

  List<List<double>> open(List<double> lngLats) => [
    for (var i = 0; i < lngLats.length; i += 2) [lngLats[i], lngLats[i + 1]],
  ];
  List<List<double>> ring(List<double> lngLats) {
    final points = open(lngLats);
    return [...points, points.first];
  }

  List<List<double>> square(double w, double s, double e, double n) =>
      ring([w, s, e, s, e, n, w, n]);

  Map<String, dynamic> polygon(List<List<List<double>>> rings) => {
    'type': 'Feature',
    'geometry': {'type': 'Polygon', 'coordinates': rings},
  };
  Map<String, dynamic> multiPolygon(List<List<List<List<double>>>> parts) => {
    'type': 'Feature',
    'geometry': {'type': 'MultiPolygon', 'coordinates': parts},
  };

  final squareWithHole = [
    square(-1, -1, 1, 1),
    square(-0.5, -0.5, 0.5, 0.5),
  ];

  bool keeps(double lng, double lat, Map<String, dynamic> feature) =>
      PolygonHitTest(lng, lat, zoom).keeps(feature, radius);

  test('a touch in a hole far from its edges is not kept', () {
    expect(keeps(0, 0, polygon(squareWithHole)), isFalse);
    expect(keeps(0.49, 0, polygon(squareWithHole)), isFalse);
  });

  test('a touch in a hole within the radius of an edge is kept', () {
    expect(keeps(0.499, 0, polygon(squareWithHole)), isTrue);
    expect(keeps(0, -0.499, polygon(squareWithHole)), isTrue);
  });

  test('a touch on the filled area or outside every ring is kept', () {
    expect(keeps(0.75, 0, polygon(squareWithHole)), isTrue);
    expect(keeps(1.5, 0, polygon(squareWithHole)), isTrue);
  });

  test('the touch longitude is wrapped', () {
    expect(keeps(360, 0, polygon(squareWithHole)), isFalse);
    expect(keeps(-360, 0, polygon(squareWithHole)), isFalse);
    expect(keeps(360.75, 0, polygon(squareWithHole)), isTrue);
  });

  test('polygons without holes and other geometries are kept', () {
    expect(
      keeps(0, 0, polygon([square(-1, -1, 1, 1)])),
      isTrue,
    );
    expect(
      keeps(0, 0, {
        'type': 'Feature',
        'geometry': {
          'type': 'Point',
          'coordinates': [5, 5],
        },
      }),
      isTrue,
    );
    expect(
      keeps(0, 0, {
        'type': 'Feature',
        'geometry': {'type': 'Polygon', 'coordinates': 'broken'},
      }),
      isTrue,
    );
  });

  test('a vertex at the touch latitude', () {
    final diamond = polygon([
      ring([0, -1, 1, 0, 0, 1, -1, 0]),
      ring([0, -0.5, 0.5, 0, 0, 0.5, -0.5, 0]),
    ]);
    expect(keeps(0, 0, diamond), isFalse);
    expect(keeps(0.75, 0, diamond), isTrue);
    expect(keeps(-0.75, 0, diamond), isTrue);
    expect(keeps(1.5, 0, diamond), isTrue);
  });

  test('a horizontal edge at the touch latitude', () {
    final notched = polygon([
      square(-1, -1, 1, 1),
      ring([-0.5, -0.5, 0.5, -0.5, 0.5, 0, 0.2, 0, 0.2, 0.5, -0.5, 0.5]),
    ]);
    expect(keeps(-0.2, 0, notched), isFalse);
    expect(keeps(0.35, -0.25, notched), isFalse);
    expect(keeps(0.35, 0.25, notched), isTrue);
  });

  test('an island inside a hole is kept', () {
    final island = multiPolygon([
      squareWithHole,
      [square(-0.1, -0.1, 0.1, 0.1)],
    ]);
    expect(keeps(0, 0, island), isTrue);
    expect(keeps(0.3, 0, island), isFalse);
  });

  test('overlapping parts are kept', () {
    final overlapping = multiPolygon([
      squareWithHole,
      [square(0.6, -0.2, 2, 0.2)],
    ]);
    expect(keeps(0.8, 0, overlapping), isTrue);
    expect(keeps(0, 0, overlapping), isFalse);
    final withoutHoles = multiPolygon([
      [square(-1, -1, 1, 1)],
      [square(0, 0, 2, 2)],
    ]);
    expect(keeps(0.5, 0.5, withoutHoles), isTrue);
  });

  test('a closing duplicate point makes no difference', () {
    final closed = polygon(squareWithHole);
    final unclosed = polygon([
      open([-1, -1, 1, -1, 1, 1, -1, 1]),
      open([-0.5, -0.5, 0.5, -0.5, 0.5, 0.5, -0.5, 0.5]),
    ]);
    for (final feature in [closed, unclosed]) {
      expect(keeps(0, 0, feature), isFalse);
      expect(keeps(-0.499, 0, feature), isTrue);
      expect(keeps(-0.499, -0.499, feature), isTrue);
    }
  });
}
