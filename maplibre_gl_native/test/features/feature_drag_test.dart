import 'dart:math' show Point;

import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/features/feature_drag.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

void main() {
  // One pixel is a hundredth of a degree, latitude growing downwards.
  final asked = <Offset>[];
  mln.LatLng latLngAt(Offset point) {
    asked.add(point);
    return mln.LatLng(latitude: point.dy / 100, longitude: point.dx / 100);
  }

  setUp(asked.clear);

  void expectLatLng(Object? actual, double latitude, double longitude) {
    final latLng = actual! as LatLng;
    expect(latLng.latitude, closeTo(latitude, 1e-9));
    expect(latLng.longitude, closeTo(longitude, 1e-9));
  }

  test('start, drag and end carry the payload of Android', () {
    final drag = FeatureDragTracker();
    expect(drag.dragging, isFalse);

    final start = drag.start(
      'a',
      const Offset(10, 20),
      latLngAt(const Offset(10, 20)),
    );
    expect(drag.dragging, isTrue);
    expect(start['id'], 'a');
    expect(start['eventType'], 'start');
    expect(start['point'], const Point<double>(10, 20));
    expectLatLng(start['origin'], 0.2, 0.1);
    expectLatLng(start['current'], 0.2, 0.1);
    expectLatLng(start['delta'], 0, 0);

    final move = drag.update(const Offset(15, 20), latLngAt)!;
    expect(move['eventType'], 'drag');
    expect(move['point'], const Point<double>(15, 20));
    expectLatLng(move['origin'], 0.2, 0.1);
    expectLatLng(move['current'], 0.2, 0.15);
    expectLatLng(move['delta'], 0, 0.05);

    final next = drag.update(const Offset(15, 30), latLngAt)!;
    expectLatLng(next['delta'], 0.1, 0);

    final end = drag.end(const Offset(16, 30), latLngAt)!;
    expect(end['eventType'], 'end');
    expectLatLng(end['current'], 0.3, 0.16);
    expectLatLng(end['delta'], 0, 0.01);
    expect(drag.dragging, isFalse);
  });

  test('a move that goes nowhere makes no drag event', () {
    final drag = FeatureDragTracker()
      ..start('a', const Offset(10, 20), latLngAt(const Offset(10, 20)));
    expect(drag.update(const Offset(10, 20), latLngAt), isNull);
  });

  test('an end where the last move was keeps it, with a zero delta', () {
    final drag = FeatureDragTracker()
      ..start('a', const Offset(10, 20), latLngAt(const Offset(10, 20)))
      ..update(const Offset(30, 40), latLngAt);
    asked.clear();
    final end = drag.end(const Offset(30, 40), latLngAt)!;
    expect(asked, isEmpty);
    expectLatLng(end['current'], 0.4, 0.3);
    expectLatLng(end['delta'], 0, 0);
  });

  test('nothing is reported without a drag, or after a cancel', () {
    final drag = FeatureDragTracker();
    expect(drag.update(const Offset(1, 1), latLngAt), isNull);
    expect(drag.end(const Offset(1, 1), latLngAt), isNull);
    drag
      ..start(null, Offset.zero, latLngAt(Offset.zero))
      ..cancel();
    expect(drag.dragging, isFalse);
    expect(drag.end(const Offset(1, 1), latLngAt), isNull);
  });

  test('a feature without an id drags with a null id', () {
    final start = FeatureDragTracker().start(
      null,
      Offset.zero,
      latLngAt(Offset.zero),
    );
    expect(start['id'], isNull);
  });

  test('deltas come from the positions the map gives, before wrapping', () {
    final drag = FeatureDragTracker()
      ..start(
        'a',
        Offset.zero,
        const mln.LatLng(longitude: 179.9),
      );
    final move = drag.update(
      const Offset(1, 0),
      (_) => const mln.LatLng(longitude: 180.1),
    )!;
    expectLatLng(move['delta'], 0, 0.2);
    expectLatLng(move['current'], 0, -179.9);
  });
}
