import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/location/native_fixes.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

void main() {
  const fix = [41.9, 12.5, 21.0, 90.0, 1.5, 5.0, 3.0, 1766400000000.0];
  final time = DateTime.fromMillisecondsSinceEpoch(1766400000000);

  group('androidLocation', () {
    test('reads the values in order, with no heading', () {
      final location = androidLocation(fix);
      expect(location.position, const LatLng(41.9, 12.5));
      expect(location.altitude, 21.0);
      expect(location.bearing, 90.0);
      expect(location.speed, 1.5);
      expect(location.horizontalAccuracy, 5.0);
      expect(location.verticalAccuracy, 3.0);
      expect(location.timestamp, time);
      expect(location.heading, isNull);
    });

    test('a NaN vertical accuracy is none', () {
      final location = androidLocation([...fix]..[6] = double.nan);
      expect(location.verticalAccuracy, isNull);
    });
  });

  group('iosLocation', () {
    test('reads the values in the order of androidLocation', () {
      final heading = iosHeading(const [10, 12, 15, 1, 2, 3, 0]);
      final location = iosLocation(fix, heading);
      final android = androidLocation(fix);
      expect(location.position, android.position);
      expect(location.altitude, android.altitude);
      expect(location.bearing, android.bearing);
      expect(location.speed, android.speed);
      expect(location.horizontalAccuracy, android.horizontalAccuracy);
      expect(location.verticalAccuracy, android.verticalAccuracy);
      expect(location.timestamp, android.timestamp);
      expect(location.heading, same(heading));
    });

    test('keeps the invalid values of Core Location as they are', () {
      final location = iosLocation(const [
        41.9,
        12.5,
        0,
        -1,
        -1,
        5,
        -1,
        0,
      ], null);
      expect(location.bearing, -1);
      expect(location.speed, -1);
      expect(location.verticalAccuracy, -1);
      expect(location.heading, isNull);
    });
  });

  group('iosHeading', () {
    test('reads the values in order', () {
      final heading = iosHeading([10, 12, 15, 1, 2, 3, 1766400000000]);
      expect(heading.trueHeading, 10);
      expect(heading.magneticHeading, 12);
      expect(heading.headingAccuracy, 15);
      expect(heading.x, 1);
      expect(heading.y, 2);
      expect(heading.z, 3);
      expect(heading.timestamp, time);
    });

    test('the compass points to true north while it is valid', () {
      expect(compassDegrees(iosHeading(const [10, 12, 15, 0, 0, 0, 0])), 10);
      expect(compassDegrees(iosHeading(const [0, 12, 15, 0, 0, 0, 0])), 0);
    });

    test('the compass falls back to magnetic north without true north', () {
      expect(compassDegrees(iosHeading(const [-1, 12, 15, 0, 0, 0, 0])), 12);
    });
  });
}
