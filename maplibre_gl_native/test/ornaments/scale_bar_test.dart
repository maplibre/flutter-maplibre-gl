import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/ornaments/ornaments.dart';

void main() {
  test('metersPerPixel follows zoom and latitude', () {
    const equator = OrnamentCamera();
    // 40075 km over one 512 pixel world.
    expect(equator.metersPerPixel, closeTo(78271.5, 0.1));
    expect(
      const OrnamentCamera(zoom: 1).metersPerPixel,
      closeTo(equator.metersPerPixel / 2, 1e-6),
    );
    expect(
      const OrnamentCamera(latitude: 60).metersPerPixel,
      closeTo(equator.metersPerPixel / 2, 1e-6),
    );
  });

  test('roundDistance picks 1, 2, 3 or 5 times a power of ten', () {
    expect(ScaleBarMeasure.roundDistance(1), 1);
    expect(ScaleBarMeasure.roundDistance(2.9), 2);
    expect(ScaleBarMeasure.roundDistance(4.2), 3);
    expect(ScaleBarMeasure.roundDistance(87), 50);
    expect(ScaleBarMeasure.roundDistance(1234), 1000);
    expect(ScaleBarMeasure.roundDistance(0.42), 0.4);
  });

  test('metric switches to km past 1000 m', () {
    final meters = ScaleBarMeasure.of(4.2, ScaleBarUnit.metric)!;
    expect(meters.label, '300 m');
    expect(meters.width, closeTo(300 / 4.2, 1e-9));

    final kilometers = ScaleBarMeasure.of(25, ScaleBarUnit.metric)!;
    expect(kilometers.label, '2 km');
    expect(kilometers.width, closeTo(80, 1e-9));
  });

  test('imperial switches to miles past one mile', () {
    expect(ScaleBarMeasure.of(1, ScaleBarUnit.imperial)!.label, '300 ft');
    expect(ScaleBarMeasure.of(50, ScaleBarUnit.imperial)!.label, '3 mi');
  });

  test('nautical uses nautical miles', () {
    expect(ScaleBarMeasure.of(40, ScaleBarUnit.nautical)!.label, '2 nm');
    expect(ScaleBarMeasure.of(4, ScaleBarUnit.nautical)!.label, '0.2 nm');
  });

  test('no measure for an invalid scale', () {
    expect(ScaleBarMeasure.of(0, ScaleBarUnit.metric), isNull);
    expect(ScaleBarMeasure.of(double.nan, ScaleBarUnit.metric), isNull);
  });
}
