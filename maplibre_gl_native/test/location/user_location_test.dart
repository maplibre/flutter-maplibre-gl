import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/location/user_location.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

void main() {
  late List<LatLng> reported;
  late List<MyLocationTrackingMode> modes;
  late List<(LatLng, MyLocationTrackingMode)> followed;
  late int dismissed;
  late UserLocationState state;

  setUp(() {
    reported = [];
    modes = [];
    followed = [];
    dismissed = 0;
    state = UserLocationState(
      onLocation: (location) => reported.add(location.position),
      onTrackingChanged: modes.add,
      onTrackingDismissed: () => dismissed++,
      follow: (location, mode) => followed.add((location.position, mode)),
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
