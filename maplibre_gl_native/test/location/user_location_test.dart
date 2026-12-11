import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/location/user_location.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

void main() {
  late List<LatLng> reported;
  late List<MyLocationTrackingMode> modes;
  late List<(LatLng, MyLocationTrackingMode)> followed;
  late List<Duration?> glides;
  late int dismissed;
  late Duration now;
  late UserLocationState state;

  setUp(() {
    reported = [];
    modes = [];
    followed = [];
    glides = [];
    dismissed = 0;
    now = Duration.zero;
    state = UserLocationState(
      onLocation: (location) => reported.add(location.position),
      onTrackingChanged: modes.add,
      onTrackingDismissed: () => dismissed++,
      follow: (location, mode, glide) {
        followed.add((location.position, mode));
        glides.add(glide);
      },
      clock: () => now,
    );
  });

  tearDown(() => state.dispose());

  ManualLocationUpdate at(double lat, double lng) =>
      ManualLocationUpdate(target: LatLng(lat, lng));

  test('a manual location needs a ManualLocationSource', () {
    state.applyOptions({'locationSource': 'platform'});
    expect(
      () => state.setManual(at(1, 2)),
      throwsA(
        isA<PlatformException>().having(
          (e) => e.code,
          'code',
          'MANUAL_LOCATION_SOURCE_DISABLED',
        ),
      ),
    );
  });

  test('a location pushed while off is kept, and reported once on', () {
    state
      ..applyOptions({'locationSource': 'manual', 'myLocationEnabled': false})
      ..setManual(at(10, 20))
      ..setManual(at(11, 21));
    expect(reported, isEmpty);
    expect(state.shown, isNull);

    state.applyOptions({'myLocationEnabled': true});
    expect(reported, [const LatLng(11, 21)]);
    expect(state.shown?.position, const LatLng(11, 21));
    expect(state.lastLatLng(), const LatLng(11, 21));

    state.setManual(at(12, 22));
    expect(reported.last, const LatLng(12, 22));
  });

  test('requestMyLocationLatLng fails as on Android', () {
    expect(
      state.lastLatLng,
      throwsA(
        isA<PlatformException>().having(
          (e) => e.code,
          'code',
          'LOCATION_DISABLED',
        ),
      ),
    );
    state.applyOptions({'locationSource': 'manual', 'myLocationEnabled': true});
    expect(
      state.lastLatLng,
      throwsA(
        isA<PlatformException>().having(
          (e) => e.code,
          'code',
          'LOCATION_UNAVAILABLE',
        ),
      ),
    );
  });

  test('tracking follows each location, and a gesture dismisses it', () {
    state
      ..applyOptions({
        'locationSource': 'manual',
        'myLocationEnabled': true,
        'myLocationTrackingMode': MyLocationTrackingMode.tracking.index,
      })
      ..setManual(at(1, 1));
    expect(modes, [MyLocationTrackingMode.tracking]);
    expect(followed, [(const LatLng(1, 1), MyLocationTrackingMode.tracking)]);

    state.onGesture();
    expect(dismissed, 1);
    expect(state.trackingMode, MyLocationTrackingMode.none);
    expect(modes.last, MyLocationTrackingMode.none);

    state.setManual(at(2, 2));
    expect(followed, hasLength(1));
    state.onGesture();
    expect(dismissed, 1);
  });

  test('the puck glides to each location, the camera in step', () {
    state
      ..applyOptions({
        'locationSource': 'manual',
        'myLocationEnabled': true,
        'myLocationTrackingMode': MyLocationTrackingMode.trackingGps.index,
      })
      ..setManual(
        const ManualLocationUpdate(
          target: LatLng(0, 179),
          bearing: 350,
          horizontalAccuracy: 10,
        ),
      );
    // The first location shows in place.
    expect(state.gliding, isFalse);
    expect(state.shown?.position, const LatLng(0, 179));
    expect(glides, [Duration.zero]);

    now = const Duration(seconds: 1);
    state.setManual(
      const ManualLocationUpdate(
        target: LatLng(2, -179),
        bearing: 10,
        horizontalAccuracy: 30,
      ),
    );
    expect(glides.last, const Duration(milliseconds: 1100));
    expect(reported.last, const LatLng(2, -179));

    // Halfway, across the antimeridian and through north.
    now += const Duration(milliseconds: 550);
    expect(state.gliding, isTrue);
    final half = state.shown!;
    expect(half.position.latitude, closeTo(1, 1e-9));
    expect(half.position.longitude.abs(), closeTo(180, 1e-9));
    expect(half.bearing, closeTo(0, 1e-9));
    expect(half.horizontalAccuracy, closeTo(20, 1e-9));

    now += const Duration(milliseconds: 550);
    expect(state.gliding, isFalse);
    expect(state.shown?.position, const LatLng(2, -179));

    // The same place with a new accuracy, as a slider sends it many times
    // a second: the glide goes on and the camera is not moved again.
    now = const Duration(milliseconds: 2500);
    state.setManual(at(5, 5));
    now += const Duration(milliseconds: 100);
    final follows = glides.length;
    for (var i = 0; i < 5; i++) {
      now += const Duration(milliseconds: 16);
      state.setManual(
        ManualLocationUpdate(
          target: const LatLng(5, 5),
          horizontalAccuracy: 50.0 + i,
        ),
      );
    }
    expect(glides, hasLength(follows));
    expect(reported.last, const LatLng(5, 5));
    expect(state.gliding, isTrue);
    expect(state.shown?.horizontalAccuracy, 54);

    // A long pause glides for at most two seconds.
    now += const Duration(minutes: 1);
    state.setManual(at(3, -178));
    expect(glides.last, const Duration(seconds: 2));
  });

  test('the style reads MyLocationStyle.toJson', () {
    const style = MyLocationStyle(
      fillColor: Color(0xFFE53935),
      accuracyCircleEnabled: false,
      pulseEnabled: true,
    );
    state.applyOptions({'myLocationStyle': style.toJson()});
    expect(state.style.fillColor, const Color(0xFFE53935));
    expect(state.style.accuracyCircleEnabled, isFalse);
    expect(state.style.pulseEnabled, isTrue);
    expect(state.style.bearingColor, isNull);

    state.applyOptions({'myLocationStyle': const MyLocationStyle().toJson()});
    expect(state.style, const PuckStyle());
  });
}
