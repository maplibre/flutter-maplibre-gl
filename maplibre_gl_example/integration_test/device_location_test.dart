// Integration test for the device location: PlatformLocationSource, the
// default.
//
// It needs a device location and the permission to read it, which the test
// can't give itself. Pass the location the device reports as
// `--dart-define=DEVICE_LOCATION=<latitude>,<longitude>` after setting it up:
//
//   Android emulator: adb shell pm grant org.maplibre.example \
//     android.permission.ACCESS_FINE_LOCATION, then send
//     adb emu geo fix <longitude> <latitude> every second while the test runs.
//   iOS simulator: xcrun simctl location booted set <latitude>,<longitude>,
//     then xcrun simctl privacy booted grant location org.maplibre.example.
//
// Without the define, only the checks that need no location run.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'support/map_harness.dart';

const _define = String.fromEnvironment('DEVICE_LOCATION');

/// The location the device reports, null without the define.
final LatLng? _deviceLocation = () {
  if (_define.isEmpty) return null;
  final parts = _define.split(',').map(double.parse).toList();
  return LatLng(parts[0], parts[1]);
}();

const _camera = CameraPosition(target: LatLng(0, 0), zoom: 3);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // The web has its own test, browser_location_web_test.dart.
  if (kIsWeb) return;

  group('device location', () {
    testWidgets('requestMyLocationLatLng answers null with the location off', (
      tester,
    ) async {
      final controller = await pumpMap(tester);
      expect(
        await pumpUntil(
          tester,
          controller.requestMyLocationLatLng(),
          'requestMyLocationLatLng',
        ),
        isNull,
      );
    });

    testWidgets(
      'the map shows, follows and reports the device location',
      skip: _deviceLocation == null,
      (tester) async {
        final expected = _deviceLocation!;
        final updates = <UserLocation>[];
        final controller = await pumpMap(
          tester,
          builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
            styleString: offlineStyle,
            initialCameraPosition: _camera,
            onMapCreated: onMapCreated,
            onStyleLoadedCallback: onStyleLoaded,
            myLocationEnabled: true,
            myLocationTrackingMode: MyLocationTrackingMode.tracking,
            trackCameraPosition: true,
            onUserLocationUpdated: updates.add,
          ),
        );

        bool near(LatLng position) =>
            (position.latitude - expected.latitude).abs() < 0.001 &&
            (position.longitude - expected.longitude).abs() < 0.001;

        await pumpUntilTrue(
          tester,
          () => updates.any((u) => near(u.position)),
          'a device location in onUserLocationUpdated',
          timeout: const Duration(seconds: 60),
        );
        final last = await pumpUntil(
          tester,
          controller.requestMyLocationLatLng(),
          'requestMyLocationLatLng',
        );
        expect(last, isNotNull);
        expect(near(last!), isTrue, reason: '$last');

        // Tracking brought the camera to the location.
        await pumpUntilTrue(
          tester,
          () {
            final camera = controller.cameraPosition;
            return camera != null && near(camera.target);
          },
          'the camera on the device location',
          timeout: const Duration(seconds: 20),
        );
      },
    );

    testWidgets(
      'the compass modes keep showing the device location',
      skip: _deviceLocation == null,
      (tester) async {
        final updates = <UserLocation>[];
        final controller = await pumpMap(
          tester,
          builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
            styleString: offlineStyle,
            initialCameraPosition: _camera,
            onMapCreated: onMapCreated,
            onStyleLoadedCallback: onStyleLoaded,
            myLocationEnabled: true,
            myLocationRenderMode: MyLocationRenderMode.compass,
            trackCameraPosition: true,
            onUserLocationUpdated: updates.add,
          ),
        );
        await pumpUntilTrue(
          tester,
          () => updates.isNotEmpty,
          'a device location',
          timeout: const Duration(seconds: 60),
        );
        await pumpUntil(
          tester,
          controller.updateMyLocationTrackingMode(
            MyLocationTrackingMode.trackingCompass,
          ),
          'updateMyLocationTrackingMode',
        );
        // The compass runs now, where the device has one, and the camera stays
        // on the location.
        await pumpFor(tester, const Duration(seconds: 3));
        final camera = controller.cameraPosition;
        expect(
          camera?.target.latitude,
          closeTo(_deviceLocation!.latitude, 0.001),
        );
      },
    );

    testWidgets(
      'a manual source takes over from the device',
      skip: _deviceLocation == null,
      (tester) async {
        final updates = <UserLocation>[];
        final controller = await pumpMap(
          tester,
          builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
            styleString: offlineStyle,
            initialCameraPosition: _camera,
            onMapCreated: onMapCreated,
            onStyleLoadedCallback: onStyleLoaded,
            myLocationEnabled: true,
            locationSource: const ManualLocationSource(),
            onUserLocationUpdated: updates.add,
          ),
        );
        await pumpUntil(
          tester,
          controller.updateManualLocation(
            const ManualLocationUpdate(target: LatLng(-33.86, 151.21)),
          ),
          'updateManualLocation',
        );
        await pumpUntilTrue(
          tester,
          () => updates.isNotEmpty,
          'the manual location',
        );
        // The device keeps sending its own; none of them reaches this map.
        await pumpFor(tester, const Duration(seconds: 3));
        expect(
          updates.map((u) => u.position.latitude),
          everyElement(closeTo(-33.86, 1e-6)),
        );
      },
    );

    testWidgets('a manual location fails on the platform source', (
      tester,
    ) async {
      final controller = await pumpMap(
        tester,
        builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
          styleString: offlineStyle,
          initialCameraPosition: _camera,
          onMapCreated: onMapCreated,
          onStyleLoadedCallback: onStyleLoaded,
          myLocationEnabled: true,
        ),
      );
      await expectFails(
        tester,
        controller.updateManualLocation(
          const ManualLocationUpdate(target: LatLng(1, 2)),
        ),
        'updateManualLocation',
        isA<PlatformException>().having(
          (e) => e.code,
          'code',
          'MANUAL_LOCATION_SOURCE_DISABLED',
        ),
      );
    });
  });
}
