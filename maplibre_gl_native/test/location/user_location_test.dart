import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/location/device_location.dart';
import 'package:maplibre_gl_native/src/location/user_location.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

import 'fakes.dart';

void main() {
  late List<LatLng> reported;
  late List<MyLocationTrackingMode> modes;
  late List<(LatLng, MyLocationTrackingMode)> followed;
  late List<Duration?> glides;
  late int dismissed;
  late Duration now;
  late FakeBackend backend;
  late DeviceLocation device;
  late UserLocationState state;

  setUp(() {
    reported = [];
    modes = [];
    followed = [];
    glides = [];
    dismissed = 0;
    now = Duration.zero;
    backend = FakeBackend();
    device = DeviceLocation(backend);
    state = UserLocationState(
      onLocation: (location) => reported.add(location.position),
      onTrackingChanged: modes.add,
      onTrackingDismissed: () => dismissed++,
      follow: (location, mode, glide) {
        followed.add((location.position, mode));
        glides.add(glide);
      },
      clock: () => now,
      device: () => device,
    )..start();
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

  test('a location pushed while off is kept, and reported once on', () async {
    state
      ..applyOptions({'locationSource': 'manual', 'myLocationEnabled': false})
      ..setManual(at(10, 20))
      ..setManual(at(11, 21));
    expect(reported, isEmpty);
    expect(state.shown, isNull);

    state.applyOptions({'myLocationEnabled': true});
    expect(reported, [const LatLng(11, 21)]);
    expect(state.shown?.position, const LatLng(11, 21));
    expect(await state.lastLatLng(), const LatLng(11, 21));

    state.setManual(at(12, 22));
    expect(reported.last, const LatLng(12, 22));
  });

  test('requestMyLocationLatLng fails as on Android', () async {
    await expectLater(
      state.lastLatLng(),
      throwsA(
        isA<PlatformException>().having(
          (e) => e.code,
          'code',
          'LOCATION_DISABLED',
        ),
      ),
    );
    state.applyOptions({'locationSource': 'manual', 'myLocationEnabled': true});
    await expectLater(
      state.lastLatLng(),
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

  group('device location', () {
    Matcher throwsCode(String code) => throwsA(
      isA<PlatformException>().having((e) => e.code, 'code', code),
    );

    test('shows and reports each location while on', () {
      state.applyOptions({'locationSource': 'platform'});
      expect(backend.calls, isEmpty);
      state.applyOptions({'myLocationEnabled': true});
      expect(backend.calls, hasLength(1));
      backend.onLocation!(fix(1));
      expect(reported, [const LatLng(1, 9)]);
      expect(state.shown?.position, const LatLng(1, 9));
      state.applyOptions({'myLocationEnabled': false});
      expect(backend.calls.last, 'stop');
    });

    test('waits for the controller, which gets the last location', () {
      // Another map already receives the location of a device that stands
      // still, so the new map only gets the last one, as it subscribes.
      device.subscribe(request: const LocationRequest(), onLocation: (_) {});
      backend.onLocation!(fix(1));

      final early = <LatLng>[];
      final map = UserLocationState(
        onLocation: (location) => early.add(location.position),
        onTrackingChanged: (_) {},
        onTrackingDismissed: () {},
        follow: (_, _, _) {},
        device: () => device,
      );
      addTearDown(map.dispose);
      map.applyOptions({
        'myLocationEnabled': true,
        'myLocationTrackingMode': MyLocationTrackingMode.tracking.index,
      });
      expect(early, isEmpty);
      map.start();
      expect(early, [const LatLng(1, 9)]);
    });

    test('takes the settings of LocationEnginePlatforms', () {
      final properties = const LocationEnginePlatforms.android(
        enableHighAccuracy: true,
      ).toList();
      state.applyOptions({
        'myLocationEnabled': true,
        'locationEngineProperties': properties,
      });
      expect(
        backend.calls.single,
        'start ${LocationRequest.fromOptions(properties)}',
      );
    });

    test('a manual source stops the device location', () {
      state.applyOptions({'myLocationEnabled': true});
      state.applyOptions({'locationSource': 'manual'});
      expect(backend.calls.last, 'stop');
    });

    test('a paused map stops it', () {
      state.applyOptions({'myLocationEnabled': true});
      state.paused = true;
      expect(backend.calls.last, 'stop');
      state.paused = false;
      expect(backend.calls.last, startsWith('start'));
    });

    test('starts once the permission is there, when the map asks again', () {
      backend.permitted = false;
      state.applyOptions({'myLocationEnabled': true});
      backend.permitted = true;
      state.retry();
      expect(backend.calls, hasLength(2));
      backend.onLocation!(fix(2));
      expect(reported, [const LatLng(2, 9)]);
    });

    test('a heading during a glide turns the camera on its way', () {
      state.applyOptions({
        'myLocationEnabled': true,
        'myLocationTrackingMode': MyLocationTrackingMode.trackingCompass.index,
      });
      backend.onLocation!(fix(1));
      now = const Duration(seconds: 1);
      backend.onLocation!(fix(2));
      followed.clear();
      glides.clear();

      now = const Duration(milliseconds: 1300);
      backend.onHeading!(90);
      expect(followed, [
        (const LatLng(2, 9), MyLocationTrackingMode.trackingCompass),
      ]);
      expect(glides, [const Duration(milliseconds: 800)]);
    });

    test('the compass modes follow the compass, the GPS modes the course', () {
      state.applyOptions({
        'myLocationEnabled': true,
        'myLocationRenderMode': MyLocationRenderMode.compass.index,
      });
      expect(backend.calls.last, 'startCompass');
      backend.onLocation!(fix(1, bearing: 30));
      expect(state.bearingOf(state.shown!), 30);
      backend.onHeading!(120);
      expect(state.bearingOf(state.shown!), 120);
      expect(state.bearingOf(state.shown!, forCamera: true), 30);

      state.setTrackingMode(MyLocationTrackingMode.trackingCompass);
      expect(state.bearingOf(state.shown!, forCamera: true), 120);
      followed.clear();
      glides.clear();
      backend.onHeading!(150);
      // The camera keeps going to the location while it turns.
      expect(followed, [
        (const LatLng(1, 9), MyLocationTrackingMode.trackingCompass),
      ]);
      expect(glides, [const Duration(milliseconds: 100)]);
      expect(state.bearingOf(state.shown!, forCamera: true), 150);

      state
        ..setTrackingMode(MyLocationTrackingMode.trackingGps)
        ..applyOptions({
          'myLocationRenderMode': MyLocationRenderMode.gps.index,
        });
      expect(backend.calls.last, 'stopCompass');
      expect(state.bearingOf(state.shown!), 30);
      expect(state.bearingOf(state.shown!, forCamera: true), 30);
    });

    test('requestMyLocationLatLng fails as on Android', () async {
      await expectLater(state.lastLatLng(), throwsCode('LOCATION_DISABLED'));
      backend.permitted = false;
      state.applyOptions({'myLocationEnabled': true});
      await expectLater(state.lastLatLng(), throwsCode('LOCATION_DISABLED'));
      backend.permitted = true;
      state.retry();
      await expectLater(state.lastLatLng(), throwsCode('LOCATION_UNAVAILABLE'));
      backend.lastKnownError = Exception('x');
      await expectLater(
        state.lastLatLng(),
        throwsCode('LOCATION_ENGINE_FAILURE'),
      );
      backend.lastKnownError = null;
      backend.platformLast = fix(7);
      expect(await state.lastLatLng(), const LatLng(7, 9));
      backend.onLocation!(fix(8));
      expect(await state.lastLatLng(), const LatLng(8, 9));
    });
  });
}
