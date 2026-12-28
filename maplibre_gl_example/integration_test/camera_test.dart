// Integration tests for the camera and the screen projection.
//
// Covered: moveCamera with every CameraUpdate kind, the values moveCamera,
// animateCamera and easeCamera complete with, including false when another
// camera call, new padding or disposing the map cuts an animation short,
// animated moves landing on their target and taking the short way across
// the antimeridian, the curves they ease along, the tilt and bearing limits
// at a low zoom, getVisibleRegion, also across the antimeridian,
// updateContentInsets, toScreenLocation /
// toScreenLocationBatch / toLatLng, getMetersPerPixelAtLatitude,
// setCameraBounds, the
// minMaxZoomPreference and cameraTargetBounds widget options, the
// controller's cached cameraPosition, the onCameraMoveStarted reason of a
// camera call and the onCameraMove / onCameraIdle callbacks, and on iOS the
// camera calls made on a map without a size.
//
// Each platform turns a CameraUpdate into its own SDK camera and does its own
// projection math (density conversion on Android, altitude-based zoom on iOS,
// maplibre-gl-js on web), so the only way to check they agree is to drive a
// real map and read the camera back.
//
// Run on Android or iOS:
//   flutter test integration_test/camera_test.dart -d <device id>
// Run on web (chromedriver on :4444):
//   flutter drive --driver=test_driver/integration_test.dart \
//     --target=integration_test/camera_test.dart -d chrome
import 'dart:async';
import 'dart:convert' show jsonEncode;
import 'dart:math';
import 'dart:typed_data' show Uint8List;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/widgets.dart'
    show EdgeInsets, Size, SizedBox, ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'support/map_harness.dart';

/// Size of the map box the harness pumps, in logical pixels.
const double _mapSize = 300;

/// Equatorial circumference used by both native SDKs and maplibre-gl-js.
const double _earthCircumference = 40075016.686;

/// Logical pixels spanned by the whole world at [zoom]. All three platforms
/// use 512 px tiles.
double _worldSize(double zoom) => 512 * pow(2, zoom).toDouble();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('moveCamera', () {
    testWidgets('newLatLng moves the target and keeps zoom', (tester) async {
      final controller = await pumpMap(tester);

      await pumpUntil(
        tester,
        controller.moveCamera(CameraUpdate.newLatLng(const LatLng(10, 20))),
        'moveCamera newLatLng',
      );

      // moveCamera is instantaneous, so the change is visible as soon as the
      // call completes, without waiting for an idle event.
      final camera = await _queryCamera(tester, controller);
      _expectLatLng(camera.target, const LatLng(10, 20), 0.01, 'target');
      expect(camera.zoom, closeTo(3, 0.05));
    });

    testWidgets('newLatLngZoom moves the target and sets zoom', (tester) async {
      final controller = await pumpMap(tester);

      await pumpUntil(
        tester,
        controller.moveCamera(
          CameraUpdate.newLatLngZoom(const LatLng(-15, 30), 6),
        ),
        'moveCamera newLatLngZoom',
      );

      final camera = await _queryCamera(tester, controller);
      _expectLatLng(camera.target, const LatLng(-15, 30), 0.01, 'target');
      expect(camera.zoom, closeTo(6, 0.05));
    });

    testWidgets('newCameraPosition sets every component', (tester) async {
      final controller = await pumpMap(tester);

      await pumpUntil(
        tester,
        controller.moveCamera(
          CameraUpdate.newCameraPosition(
            const CameraPosition(
              target: LatLng(10, 20),
              zoom: 5,
              bearing: 30,
              tilt: 20,
            ),
          ),
        ),
        'moveCamera newCameraPosition',
      );

      final camera = await _queryCamera(tester, controller);
      _expectLatLng(camera.target, const LatLng(10, 20), 0.01, 'target');
      expect(camera.zoom, closeTo(5, 0.05));
      expect(camera.bearing, closeTo(30, 0.5));
      expect(camera.tilt, closeTo(20, 0.5));
    });

    testWidgets('newLatLngBounds fits the bounds inside the padding', (
      tester,
    ) async {
      final controller = await pumpMap(tester);
      final bounds = LatLngBounds(
        southwest: const LatLng(-10, -10),
        northeast: const LatLng(10, 10),
      );

      await pumpUntil(
        tester,
        controller.moveCamera(CameraUpdate.newLatLngBounds(bounds)),
        'moveCamera newLatLngBounds without padding',
      );
      final unpadded = await _queryCamera(tester, controller);
      _expectLatLng(unpadded.target, const LatLng(0, 0), 0.05, 'target');

      // 50 logical pixels on each side leaves 200 of the 300 for the bounds,
      // so the fitted zoom drops by log2(300 / 200).
      await pumpUntil(
        tester,
        controller.moveCamera(
          CameraUpdate.newLatLngBounds(
            bounds,
            left: 50,
            top: 50,
            right: 50,
            bottom: 50,
          ),
        ),
        'moveCamera newLatLngBounds with padding',
      );
      final padded = await _queryCamera(tester, controller);
      _expectLatLng(padded.target, const LatLng(0, 0), 0.05, 'target');
      expect(
        unpadded.zoom - padded.zoom,
        closeTo(log(_mapSize / (_mapSize - 100)) / ln2, 0.1),
        reason:
            'padding is in logical pixels '
            '(unpadded ${unpadded.zoom}, padded ${padded.zoom})',
      );

      final region = await pumpUntil(
        tester,
        controller.getVisibleRegion(),
        'getVisibleRegion',
      );
      expect(region.contains(bounds.southwest), isTrue, reason: '$region');
      expect(region.contains(bounds.northeast), isTrue, reason: '$region');
    });

    testWidgets('zoomTo, zoomIn, zoomOut and zoomBy change only the zoom', (
      tester,
    ) async {
      final controller = await pumpMap(
        tester,
        initialCameraPosition: const CameraPosition(
          target: LatLng(5, 5),
          zoom: 3,
        ),
      );

      Future<void> expectZoom(CameraUpdate update, double zoom) async {
        await pumpUntil(tester, controller.moveCamera(update), '$update');
        final camera = await _queryCamera(tester, controller);
        expect(camera.zoom, closeTo(zoom, 0.05), reason: '$update');
        _expectLatLng(camera.target, const LatLng(5, 5), 0.01, '$update');
      }

      await expectZoom(CameraUpdate.zoomTo(6), 6);
      await expectZoom(CameraUpdate.zoomIn(), 7);
      await expectZoom(CameraUpdate.zoomOut(), 6);
      await expectZoom(CameraUpdate.zoomBy(1.5), 7.5);
      await expectZoom(CameraUpdate.zoomBy(-2.5), 5);
    });

    testWidgets('zoomBy with a focus keeps the focus point in place', (
      tester,
    ) async {
      final controller = await pumpMap(tester);
      const focus = Offset(300, 120);

      final anchor = await pumpUntil(
        tester,
        controller.toLatLng(Point(focus.dx, focus.dy)),
        'toLatLng focus',
      );
      await pumpUntil(
        tester,
        controller.moveCamera(CameraUpdate.zoomBy(1, focus)),
        'moveCamera zoomBy focus',
      );

      final camera = await _queryCamera(tester, controller);
      expect(camera.zoom, closeTo(4, 0.05));
      // The documented contract: the geographic point under the focus stays
      // under it. Recentring on the focus would move it to the view center.
      final after = await pumpUntil(
        tester,
        controller.toScreenLocation(anchor),
        'toScreenLocation anchor',
      );
      expect(after.x, closeTo(focus.dx, 3), reason: 'x of $after');
      expect(after.y, closeTo(focus.dy, 3), reason: 'y of $after');
    });

    testWidgets('scrollBy pans by logical pixels', (tester) async {
      final controller = await pumpMap(tester);

      final result = await pumpUntil(
        tester,
        controller.moveCamera(CameraUpdate.scrollBy(100, 0)),
        'moveCamera scrollBy',
      );

      final camera = await _queryCamera(tester, controller);
      // 100 logical pixels east at zoom 3, on the equator.
      final expectedLng = 100 / _worldSize(3) * 360;
      _expectLatLng(camera.target, LatLng(0, expectedLng), 0.3, 'target');
      expect(camera.zoom, closeTo(3, 0.05));

      // A scroll that moved the camera is a success like any other update.
      expect(result, isTrue, reason: 'scrollBy');
    });

    testWidgets('bearingTo and tiltTo rotate and pitch in place', (
      tester,
    ) async {
      final controller = await pumpMap(tester);

      await pumpUntil(
        tester,
        controller.moveCamera(CameraUpdate.bearingTo(45)),
        'moveCamera bearingTo',
      );
      var camera = await _queryCamera(tester, controller);
      expect(camera.bearing, closeTo(45, 0.5));
      expect(camera.zoom, closeTo(3, 0.05));
      _expectLatLng(camera.target, const LatLng(0, 0), 0.01, 'after bearing');

      await pumpUntil(
        tester,
        controller.moveCamera(CameraUpdate.tiltTo(30)),
        'moveCamera tiltTo',
      );
      camera = await _queryCamera(tester, controller);
      expect(camera.tilt, closeTo(30, 0.5));
      // Tilting must not undo the earlier rotation.
      expect(camera.bearing, closeTo(45, 0.5));
      _expectLatLng(camera.target, const LatLng(0, 0), 0.01, 'after tilt');
    });

    testWidgets('tiltTo keeps the zoom away from the equator', (tester) async {
      // On iOS the zoom follows from the camera altitude, the pitch and the
      // latitude together, so a tilt that kept the altitude moved the zoom
      // there (#1060). Android and web keep it.
      final controller = await pumpMap(
        tester,
        initialCameraPosition: const CameraPosition(
          target: LatLng(45, 10),
          zoom: 6,
        ),
      );

      for (final tilt in [40.0, 20.0, 0.0]) {
        await pumpUntil(
          tester,
          controller.moveCamera(CameraUpdate.tiltTo(tilt)),
          'moveCamera tiltTo $tilt',
        );
        final camera = await _queryCamera(tester, controller);
        expect(camera.tilt, closeTo(tilt, 0.5));
        expect(camera.zoom, closeTo(6, 0.05), reason: 'zoom after tilt $tilt');
        _expectLatLng(
          camera.target,
          const LatLng(45, 10),
          0.01,
          'after tilt $tilt',
        );
      }
    });

    testWidgets('tilt and bearing work at a low zoom, and the tilt stops at '
        '60', (tester) async {
      // The SDKs and maplibre-gl-js allow 60 degrees of tilt and any bearing
      // at every zoom. MapLibre Native's C API, left to its defaults, tilts
      // less at a low zoom and keeps north up there.
      final controller = await pumpMap(tester);

      for (final zoom in [2.0, 10.0]) {
        await pumpUntil(
          tester,
          controller.moveCamera(
            CameraUpdate.newCameraPosition(
              CameraPosition(
                target: const LatLng(0, 0),
                zoom: zoom,
                bearing: 120,
                tilt: 60,
              ),
            ),
          ),
          'moveCamera at zoom $zoom',
        );
        var camera = await _queryCamera(tester, controller);
        expect(camera.tilt, closeTo(60, 0.5), reason: 'tilt at zoom $zoom');
        expect(
          camera.bearing,
          closeTo(120, 0.5),
          reason: 'bearing at zoom $zoom',
        );
        expect(camera.zoom, closeTo(zoom, 0.05), reason: 'zoom $zoom');

        await pumpUntil(
          tester,
          controller.moveCamera(CameraUpdate.tiltTo(75)),
          'moveCamera tiltTo 75 at zoom $zoom',
        );
        camera = await _queryCamera(tester, controller);
        expect(camera.tilt, closeTo(60, 0.5), reason: 'max tilt at $zoom');
      }
    });

    testWidgets('newLatLngBounds puts the bounds in the middle of uneven '
        'padding', (tester) async {
      final controller = await pumpMap(tester);
      final bounds = LatLngBounds(
        southwest: const LatLng(-10, -10),
        northeast: const LatLng(10, 10),
      );
      // 60 on the left and 100 at the bottom leave a 240 x 200 area from
      // (60, 0) to (300, 200), centered at (180, 100). These bounds are a
      // little taller than wide in web mercator, so the height limits the
      // fit: their north and south edges touch the top and the bottom of
      // the area.
      const areaLeft = 60.0;
      const areaBottom = 200.0;
      const areaCenterX = (areaLeft + _mapSize) / 2;
      const areaCenterY = areaBottom / 2;
      final update = CameraUpdate.newLatLngBounds(
        bounds,
        left: areaLeft,
        bottom: _mapSize - areaBottom,
      );

      Future<Point<num>> screen(LatLng point, String label) => pumpUntil(
        tester,
        controller.toScreenLocation(point),
        '$label toScreenLocation $point',
      );

      final moves = <String, Future<bool?> Function()>{
        'moveCamera': () => controller.moveCamera(update),
        'animateCamera': () => controller.animateCamera(
          update,
          duration: const Duration(milliseconds: 400),
        ),
        'easeCamera': () => controller.easeCamera(
          update,
          duration: const Duration(milliseconds: 400),
        ),
      };
      for (final entry in moves.entries) {
        final label = entry.key;
        await pumpUntil(
          tester,
          controller.moveCamera(
            CameraUpdate.newLatLngZoom(const LatLng(0, 0), 3),
          ),
          '$label reset',
        );
        await pumpUntil(tester, entry.value(), label);

        // Animated moves may complete when they start, so wait for the
        // bounds center to settle in the middle of the padded area.
        final center = await pumpUntilValue(
          tester,
          () => screen(const LatLng(0, 0), label),
          (point) =>
              (point.x - areaCenterX).abs() < 3 &&
              (point.y - areaCenterY).abs() < 3,
          '$label bounds center at ($areaCenterX, $areaCenterY)',
        );
        expect(center.x, closeTo(areaCenterX, 3), reason: label);
        expect(center.y, closeTo(areaCenterY, 3), reason: label);

        final north = await screen(const LatLng(10, 0), label);
        final south = await screen(const LatLng(-10, 0), label);
        expect(north.y, closeTo(0, 3), reason: '$label north edge');
        expect(
          south.y,
          closeTo(areaBottom, 3),
          reason: '$label south edge',
        );

        // The camera target stays the coordinate at the center of the view,
        // here south-west of the bounds center.
        final camera = await _queryCamera(tester, controller);
        final viewCenter = await pumpUntil(
          tester,
          controller.toLatLng(const Point(_mapSize / 2, _mapSize / 2)),
          '$label toLatLng view center',
        );
        _expectLatLng(camera.target, viewCenter, 0.05, '$label target');
        expect(camera.target.latitude, lessThan(0), reason: label);
        expect(camera.target.longitude, lessThan(0), reason: label);
      }
    });

    testWidgets('newLatLngBounds padding does not outlive the move', (
      tester,
    ) async {
      final controller = await pumpMap(tester);
      final bounds = LatLngBounds(
        southwest: const LatLng(-10, -10),
        northeast: const LatLng(10, 10),
      );

      await pumpUntil(
        tester,
        controller.moveCamera(
          CameraUpdate.newLatLngBounds(
            bounds,
            left: 60,
            top: 10,
            right: 0,
            bottom: 100,
          ),
        ),
        'moveCamera newLatLngBounds with padding',
      );

      // A later move to a coordinate puts it at the center of the view. Had
      // the bounds padding stayed on the map, it would land at the center of
      // the padded area instead.
      await pumpUntil(
        tester,
        controller.moveCamera(CameraUpdate.newLatLng(const LatLng(5, 5))),
        'moveCamera newLatLng',
      );
      final camera = await _queryCamera(tester, controller);
      _expectLatLng(camera.target, const LatLng(5, 5), 0.01, 'target');
      final point = await pumpUntil(
        tester,
        controller.toScreenLocation(const LatLng(5, 5)),
        'toScreenLocation target',
      );
      expect(point.x, closeTo(_mapSize / 2, 2), reason: '$point');
      expect(point.y, closeTo(_mapSize / 2, 2), reason: '$point');

      // A fit without padding centers the bounds in the whole view again.
      await pumpUntil(
        tester,
        controller.moveCamera(CameraUpdate.newLatLngBounds(bounds)),
        'moveCamera newLatLngBounds without padding',
      );
      final unpadded = await _queryCamera(tester, controller);
      _expectLatLng(unpadded.target, const LatLng(0, 0), 0.05, 'fit target');
      final center = await pumpUntil(
        tester,
        controller.toScreenLocation(const LatLng(0, 0)),
        'toScreenLocation bounds center',
      );
      expect(center.x, closeTo(_mapSize / 2, 2), reason: '$center');
      expect(center.y, closeTo(_mapSize / 2, 2), reason: '$center');
    });

    testWidgets('newLatLngBounds keeps the bearing and centers the bounds '
        'in the padding', (tester) async {
      final controller = await pumpMap(tester);
      final bounds = LatLngBounds(
        southwest: const LatLng(-10, -10),
        northeast: const LatLng(10, 10),
      );
      await pumpUntil(
        tester,
        controller.moveCamera(
          CameraUpdate.newCameraPosition(
            const CameraPosition(target: LatLng(0, 0), zoom: 3, bearing: 30),
          ),
        ),
        'moveCamera bearing 30',
      );

      // 60 on the left and 100 at the bottom leave an area centered at
      // (180, 100). The bounds are fitted as seen at bearing 30, and the
      // shift for the padding is on screen, so their center still lands in
      // the middle of the area.
      await pumpUntil(
        tester,
        controller.moveCamera(
          CameraUpdate.newLatLngBounds(bounds, left: 60, bottom: 100),
        ),
        'moveCamera newLatLngBounds with padding',
      );

      final camera = await _queryCamera(tester, controller);
      expect(camera.bearing, closeTo(30, 0.5), reason: 'bearing');
      final center = await pumpUntil(
        tester,
        controller.toScreenLocation(const LatLng(0, 0)),
        'toScreenLocation bounds center',
      );
      expect(center.x, closeTo(180, 3), reason: '$center');
      expect(center.y, closeTo(100, 3), reason: '$center');
    });

    testWidgets('newLatLngBounds padding adds to the content insets', (
      tester,
    ) async {
      final controller = await pumpMap(tester);
      final bounds = LatLngBounds(
        southwest: const LatLng(-10, -10),
        northeast: const LatLng(10, 10),
      );
      await pumpUntil(
        tester,
        controller.updateContentInsets(
          const EdgeInsets.only(top: 40, right: 20),
        ),
        'updateContentInsets',
      );

      // The insets and the padding together leave a 220 x 200 area from
      // (60, 40) to (280, 240), centered at (170, 140). The bounds are a
      // little taller than wide in web mercator, so the height limits the
      // fit: their north and south edges touch the top and the bottom of
      // the area.
      await pumpUntil(
        tester,
        controller.moveCamera(
          CameraUpdate.newLatLngBounds(bounds, left: 60, bottom: 60),
        ),
        'moveCamera newLatLngBounds with padding',
      );

      Future<Point<num>> screen(LatLng point) => pumpUntil(
        tester,
        controller.toScreenLocation(point),
        'toScreenLocation $point',
      );
      final center = await screen(const LatLng(0, 0));
      expect(center.x, closeTo(170, 3), reason: '$center');
      expect(center.y, closeTo(140, 3), reason: '$center');
      final north = await screen(const LatLng(10, 0));
      final south = await screen(const LatLng(-10, 0));
      expect(north.y, closeTo(40, 3), reason: 'north edge $north');
      expect(south.y, closeTo(240, 3), reason: 'south edge $south');
    });

    testWidgets('reports success for each update kind', (tester) async {
      final controller = await pumpMap(tester);
      final updates = <String, CameraUpdate>{
        'newLatLng': CameraUpdate.newLatLng(const LatLng(1, 1)),
        'newLatLngZoom': CameraUpdate.newLatLngZoom(const LatLng(2, 2), 4),
        'newCameraPosition': CameraUpdate.newCameraPosition(
          const CameraPosition(target: LatLng(3, 3), zoom: 4),
        ),
        'newLatLngBounds': CameraUpdate.newLatLngBounds(
          LatLngBounds(
            southwest: const LatLng(-5, -5),
            northeast: const LatLng(5, 5),
          ),
          left: 10,
          top: 10,
          right: 10,
          bottom: 10,
        ),
        'zoomTo': CameraUpdate.zoomTo(5),
        'zoomIn': CameraUpdate.zoomIn(),
        'zoomOut': CameraUpdate.zoomOut(),
        'zoomBy': CameraUpdate.zoomBy(0.5),
        'bearingTo': CameraUpdate.bearingTo(10),
        'tiltTo': CameraUpdate.tiltTo(10),
      };
      for (final entry in updates.entries) {
        final result = await pumpUntil(
          tester,
          controller.moveCamera(entry.value),
          'moveCamera ${entry.key}',
        );
        expect(result, isTrue, reason: entry.key);
      }
    });
  });

  group('animated moves', () {
    testWidgets('animateCamera lands on the target', (tester) async {
      final controller = await pumpMap(tester);
      const target = CameraPosition(
        target: LatLng(20, -30),
        zoom: 5,
        bearing: 20,
        tilt: 15,
      );

      final result = await pumpUntil(
        tester,
        controller.animateCamera(
          CameraUpdate.newCameraPosition(target),
          duration: const Duration(milliseconds: 600),
        ),
        'animateCamera',
      );
      expect(result, isTrue);

      // true means the camera arrived, so it is already on target.
      final camera = await _queryCamera(tester, controller);
      _expectLatLng(camera.target, target.target, 0.05, 'animated target');
      expect(camera.zoom, closeTo(5, 0.05));
      expect(camera.bearing, closeTo(20, 0.5));
      expect(camera.tilt, closeTo(15, 0.5));
    });

    testWidgets(
      'an animateCamera cut short by another completes with false',
      (tester) async {
        final controller = await pumpMap(tester);
        const target = CameraPosition(target: LatLng(10, 10), zoom: 4);

        final first = controller.animateCamera(
          CameraUpdate.newLatLngZoom(const LatLng(40, 40), 8),
          duration: const Duration(seconds: 5),
        );
        await pumpFor(tester, const Duration(milliseconds: 300));
        final second = controller.animateCamera(
          CameraUpdate.newCameraPosition(target),
          duration: const Duration(milliseconds: 300),
        );

        expect(
          await pumpUntil(tester, first, 'interrupted animateCamera'),
          isFalse,
        );
        expect(await pumpUntil(tester, second, 'second animateCamera'), isTrue);
        final camera = await _queryCamera(tester, controller);
        expect(_isNear(camera, target), isTrue, reason: '$camera');
      },
    );

    testWidgets(
      'an animateCamera cut short by moveCamera completes with false',
      (tester) async {
        final controller = await pumpMap(tester);

        final animation = controller.animateCamera(
          CameraUpdate.newLatLngZoom(const LatLng(40, 40), 8),
          duration: const Duration(seconds: 5),
        );
        await pumpFor(tester, const Duration(milliseconds: 300));
        await pumpUntil(
          tester,
          controller.moveCamera(CameraUpdate.newLatLng(const LatLng(-5, -5))),
          'moveCamera',
        );

        expect(
          await pumpUntil(tester, animation, 'interrupted animateCamera'),
          isFalse,
        );
      },
    );

    testWidgets(
      'an animateCamera resized and then cut short completes with false',
      (tester) async {
        // Resizing the map moves the camera at once without ending the
        // animation. On iOS that change once read as the animation's end, so
        // the moveCamera that really cut it short went unnoticed and the
        // animation completed with true.
        final size = ValueNotifier(const Size(_mapSize, _mapSize));
        addTearDown(size.dispose);
        final controller = await pumpMap(tester, resizableSize: size);

        final animation = controller.animateCamera(
          CameraUpdate.newLatLngZoom(const LatLng(40, 40), 8),
          duration: const Duration(seconds: 5),
        );
        await pumpFor(tester, const Duration(milliseconds: 300));
        size.value = const Size(_mapSize, _mapSize - 100);
        await pumpFor(tester, const Duration(milliseconds: 500));
        await pumpUntil(
          tester,
          controller.moveCamera(CameraUpdate.newLatLng(const LatLng(-5, -5))),
          'moveCamera',
        );

        expect(
          await pumpUntil(tester, animation, 'interrupted animateCamera'),
          isFalse,
        );
      },
    );

    testWidgets(
      'an animateCamera cut short by new padding completes with false',
      (tester) async {
        final controller = await pumpMap(tester);

        final animation = controller.animateCamera(
          CameraUpdate.newLatLngZoom(const LatLng(40, 40), 8),
          duration: const Duration(seconds: 5),
        );
        await pumpFor(tester, const Duration(milliseconds: 300));
        await pumpUntil(
          tester,
          controller.setPadding(bottom: 100),
          'setPadding',
        );

        expect(
          await pumpUntil(tester, animation, 'interrupted animateCamera'),
          isFalse,
        );
      },
    );

    testWidgets(
      'an easeCamera cut short by another completes with false',
      (tester) async {
        final controller = await pumpMap(tester);
        const target = CameraPosition(target: LatLng(-10, 20), zoom: 4);

        final first = controller.easeCamera(
          CameraUpdate.newLatLngZoom(const LatLng(40, 40), 8),
          duration: const Duration(seconds: 5),
        );
        await pumpFor(tester, const Duration(milliseconds: 300));
        final second = controller.easeCamera(
          CameraUpdate.newCameraPosition(target),
          duration: const Duration(milliseconds: 300),
        );

        expect(
          await pumpUntil(tester, first, 'interrupted easeCamera'),
          isFalse,
        );
        expect(await pumpUntil(tester, second, 'second easeCamera'), isTrue);
        final camera = await _queryCamera(tester, controller);
        expect(_isNear(camera, target), isTrue, reason: '$camera');
      },
    );

    // The map goes away with the animation still running: the waiting call
    // completes with false instead of never.
    testWidgets(
      'an animateCamera cut short by disposing the map completes with false',
      (tester) async {
        final controller = await pumpMap(tester);

        final animation = controller.animateCamera(
          CameraUpdate.newLatLngZoom(const LatLng(40, 40), 8),
          duration: const Duration(seconds: 30),
        );
        await pumpFor(tester, const Duration(milliseconds: 300));
        await tester.pumpWidget(const SizedBox());

        expect(
          await pumpUntil(tester, animation, 'animateCamera on a disposed map'),
          isFalse,
        );
      },
    );

    testWidgets(
      'an easeCamera cut short by disposing the map completes with false',
      (tester) async {
        final controller = await pumpMap(tester);

        final animation = controller.easeCamera(
          CameraUpdate.newLatLngZoom(const LatLng(40, 40), 8),
          duration: const Duration(seconds: 30),
        );
        await pumpFor(tester, const Duration(milliseconds: 300));
        await tester.pumpWidget(const SizedBox());

        expect(
          await pumpUntil(tester, animation, 'easeCamera on a disposed map'),
          isFalse,
        );
      },
    );

    testWidgets(
      'an animateCamera with a zero duration completes with true',
      (tester) async {
        final controller = await pumpMap(tester);
        const target = CameraPosition(target: LatLng(12, -8), zoom: 4);

        final result = await pumpUntil(
          tester,
          controller.animateCamera(
            CameraUpdate.newCameraPosition(target),
            duration: Duration.zero,
          ),
          'animateCamera with a zero duration',
        );

        expect(result, isTrue);
        final camera = await _queryCamera(tester, controller);
        expect(_isNear(camera, target), isTrue, reason: '$camera');
      },
    );

    testWidgets(
      'an animateCamera to where the camera already is completes with true',
      (tester) async {
        final controller = await pumpMap(tester);
        final here = await _queryCamera(tester, controller);

        final result = await pumpUntil(
          tester,
          controller.animateCamera(
            CameraUpdate.newCameraPosition(here),
            duration: const Duration(milliseconds: 300),
          ),
          'animateCamera to the current camera',
        );

        expect(result, isTrue);
      },
    );

    testWidgets('easeCamera completes once the camera is on target', (
      tester,
    ) async {
      final controller = await pumpMap(tester);
      const target = CameraPosition(target: LatLng(-20, 40), zoom: 6);

      final result = await pumpUntil(
        tester,
        controller.easeCamera(
          CameraUpdate.newCameraPosition(target),
          duration: const Duration(milliseconds: 600),
        ),
        'easeCamera',
      );
      expect(result, isTrue);

      // The documented contract is that true means the animation finished,
      // so the camera is already there when the future completes.
      final camera = await _queryCamera(tester, controller);
      _expectLatLng(camera.target, target.target, 0.05, 'eased target');
      expect(camera.zoom, closeTo(6, 0.05));
    });

    testWidgets('easeCamera with a zoom update lands on the zoom', (
      tester,
    ) async {
      final controller = await pumpMap(tester);

      await pumpUntil(
        tester,
        controller.easeCamera(
          CameraUpdate.zoomTo(7),
          duration: const Duration(milliseconds: 400),
          interpolation: CameraAnimationInterpolation.linear,
        ),
        'easeCamera zoomTo',
      );

      await pumpUntilValue(
        tester,
        () => _queryCamera(tester, controller),
        (camera) => (camera.zoom - 7).abs() < 0.05,
        'zoom 7 after easeCamera',
      );
    });

    testWidgets('animateCamera and easeCamera take the short way across the '
        'antimeridian', (tester) async {
      final longitudes = <double>[];
      final controller = await pumpMap(
        tester,
        builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
          styleString: offlineStyle,
          initialCameraPosition: const CameraPosition(
            target: LatLng(0, 170),
            zoom: 3,
          ),
          trackCameraPosition: true,
          onCameraMove: (position) => longitudes.add(position.target.longitude),
          onMapCreated: onMapCreated,
          onStyleLoadedCallback: onStyleLoaded,
        ),
      );
      await pumpFor(tester, const Duration(milliseconds: 500));

      // Back and forth across the antimeridian, then 10 degrees further from
      // its east side. The way round the world would be over 300 degrees.
      const duration = Duration(milliseconds: 600);
      final moves = <(LatLng, Future<bool?> Function(CameraUpdate))>[
        (
          const LatLng(0, -170),
          (update) => controller.animateCamera(update, duration: duration),
        ),
        (
          const LatLng(0, 170),
          (update) => controller.easeCamera(update, duration: duration),
        ),
        (
          const LatLng(0, -170),
          (update) => controller.easeCamera(update, duration: duration),
        ),
        (
          const LatLng(0, -160),
          (update) => controller.animateCamera(update, duration: duration),
        ),
      ];
      for (final (target, move) in moves) {
        longitudes.clear();
        await pumpUntil(
          tester,
          move(CameraUpdate.newLatLng(target)),
          'camera move to $target',
        );
        await pumpUntilValue(
          tester,
          () => _queryCamera(tester, controller),
          (camera) => (camera.target.longitude - target.longitude).abs() < 0.05,
          'camera at $target',
        );
        expect(longitudes, isNotEmpty, reason: 'onCameraMove to $target');
        for (final longitude in longitudes) {
          expect(
            longitude.abs(),
            greaterThan(155),
            reason: 'on the way to $target',
          );
        }
      }
    });
  });

  group('easing', () {
    for (final interpolation in [
      null,
      ...CameraAnimationInterpolation.values,
    ]) {
      testWidgets(
        'easeCamera eases along ${interpolation?.name ?? 'the default curve'}',
        (tester) async {
          const duration = Duration(seconds: 2);
          final samples = await _recordWay(
            tester,
            duration,
            (controller, update) => controller.easeCamera(
              update,
              duration: duration,
              interpolation: interpolation,
            ),
          );

          final curve = _easeCameraCurve(interpolation);
          for (final time in [0.2, 0.35, 0.5, 0.65, 0.8]) {
            expect(
              _progressAt(samples, time),
              closeTo(_cubicBezier(time, curve), 0.08),
              reason: 'share of the way at $time of the duration ($samples)',
            );
          }
        },
      );
    }

    // Without a duration both SDKs ease along MapLibre Native's own curve,
    // (0, 0, 0.25, 1), for 300 ms: more than 80% of the way at half time.
    // maplibre-gl-js has its own duration and curves.
    final calls =
        <String, Future<bool?> Function(MapLibreMapController, CameraUpdate)>{
          'easeCamera': (controller, update) => controller.easeCamera(update),
          'animateCamera': (controller, update) =>
              controller.animateCamera(update),
        };
    for (final MapEntry(key: name, value: move) in calls.entries) {
      testWidgets(
        '$name without a duration eases out',
        (tester) async {
          final samples = await _recordWay(
            tester,
            const Duration(milliseconds: 300),
            move,
          );

          expect(
            _progressAt(samples, 0.5),
            greaterThan(0.65),
            reason: 'share of the way at half time ($samples)',
          );
        },
        skip: kIsWeb,
      );
    }

    // The MapLibre Android location component tilts linearly, with a system
    // ValueAnimator that the CI emulator, run with animations off, ends at
    // once; so this runs on iOS only. Web has no location component.
    testWidgets('setTrackingCameraOptions tilts at constant speed', (
      tester,
    ) async {
      const duration = Duration(seconds: 2);
      const tilt = 40.0;
      // (share of the duration, share of the tilt) for each onCameraMove.
      final samples = <(double, double)>[];
      final clock = Stopwatch();
      final controller = await pumpMap(
        tester,
        builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
          styleString: offlineStyle,
          initialCameraPosition: const CameraPosition(
            target: LatLng(0, 0),
            zoom: 3,
          ),
          myLocationEnabled: true,
          locationSource: const ManualLocationSource(),
          myLocationTrackingMode: MyLocationTrackingMode.tracking,
          trackCameraPosition: true,
          onCameraMove: (position) {
            if (!clock.isRunning) return;
            samples.add((
              clock.elapsedMicroseconds / duration.inMicroseconds,
              position.tilt / tilt,
            ));
          },
          onMapCreated: onMapCreated,
          onStyleLoadedCallback: onStyleLoaded,
        ),
      );
      await pumpUntil(
        tester,
        controller.updateManualLocation(
          ManualLocationUpdate(
            target: const LatLng(0, 0),
            horizontalAccuracy: 5,
            timestamp: DateTime.now(),
          ),
        ),
        'updateManualLocation',
      );
      await pumpFor(tester, const Duration(seconds: 1));

      clock.start();
      await pumpUntil(
        tester,
        controller.setTrackingCameraOptions(tilt: tilt, duration: duration),
        'setTrackingCameraOptions',
      );
      clock.stop();

      for (final time in [0.2, 0.35, 0.5, 0.65, 0.8]) {
        expect(
          _progressAt(samples, time),
          // Tight: MLNMapView's default curve is never more than 0.07 off.
          closeTo(time, 0.04),
          reason: 'share of the tilt at $time of the duration ($samples)',
        );
      }
    }, skip: kIsWeb || defaultTargetPlatform != TargetPlatform.iOS);
  });

  group('tracked camera and callbacks', () {
    testWidgets('cameraPosition follows moves with trackCameraPosition', (
      tester,
    ) async {
      final controller = await pumpMap(
        tester,
        builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
          styleString: offlineStyle,
          initialCameraPosition: const CameraPosition(
            target: LatLng(0, 0),
            zoom: 3,
          ),
          trackCameraPosition: true,
          onMapCreated: onMapCreated,
          onStyleLoadedCallback: onStyleLoaded,
        ),
      );

      await pumpUntil(
        tester,
        controller.moveCamera(
          CameraUpdate.newLatLngZoom(const LatLng(12, 34), 5),
        ),
        'moveCamera',
      );

      // The cached position arrives through the platform's camera events, so
      // it can lag the move by a frame or two.
      final cached = await pumpUntilValue(
        tester,
        () async => controller.cameraPosition,
        (camera) =>
            camera != null &&
            _isNear(
              camera,
              const CameraPosition(target: LatLng(12, 34), zoom: 5),
            ),
        'cached cameraPosition',
      );
      final queried = await _queryCamera(tester, controller);
      _expectLatLng(cached!.target, queried.target, 0.01, 'cached vs query');
      expect(cached.zoom, closeTo(queried.zoom, 0.05));

      await pumpUntilValue(
        tester,
        () async => controller.isCameraMoving,
        (moving) => !moving,
        'isCameraMoving false after the move',
      );
    });

    testWidgets('onCameraMove and onCameraIdle fire for an animation', (
      tester,
    ) async {
      final moves = <CameraPosition>[];
      var idles = 0;
      final controller = await pumpMap(
        tester,
        builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
          styleString: offlineStyle,
          initialCameraPosition: const CameraPosition(
            target: LatLng(0, 0),
            zoom: 3,
          ),
          trackCameraPosition: true,
          onCameraMove: moves.add,
          onCameraIdle: () => idles++,
          onMapCreated: onMapCreated,
          onStyleLoadedCallback: onStyleLoaded,
        ),
      );

      // Let any startup camera events drain before counting.
      await pumpFor(tester, const Duration(milliseconds: 500));
      moves.clear();
      idles = 0;

      await pumpUntil(
        tester,
        controller.animateCamera(
          CameraUpdate.newLatLngZoom(const LatLng(10, 10), 5),
          duration: const Duration(milliseconds: 800),
        ),
        'animateCamera',
      );
      await pumpUntilValue(
        tester,
        () async => idles,
        (count) => count > 0,
        'onCameraIdle',
      );

      expect(moves, isNotEmpty, reason: 'onCameraMove during the animation');
      // Every reported position is finite; the controller drops the rest.
      for (final position in moves) {
        expect(position.zoom.isFinite, isTrue, reason: '$position');
      }
      // The last onCameraMove is where the camera stopped, as onCameraIdle
      // reports it, not the frame before (#1122).
      final stopped = controller.cameraPosition!;
      _expectLatLng(moves.last.target, stopped.target, 1e-9, 'last move');
      expect(moves.last.zoom, closeTo(stopped.zoom, 1e-9));
      // The last idle leaves the camera on the target.
      await pumpUntilValue(
        tester,
        () => _queryCamera(tester, controller),
        (camera) => _isNear(
          camera,
          const CameraPosition(target: LatLng(10, 10), zoom: 5),
        ),
        'camera at target after idle',
      );
    });

    testWidgets(
      'a move without animation reaches onCameraMove before onCameraIdle',
      (tester) async {
        // A position for each onCameraMove, null for each onCameraIdle.
        final events = <CameraPosition?>[];
        final controller = await pumpMap(
          tester,
          builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
            styleString: offlineStyle,
            initialCameraPosition: const CameraPosition(
              target: LatLng(0, 0),
              zoom: 3,
            ),
            trackCameraPosition: true,
            onCameraMove: events.add,
            onCameraIdle: () => events.add(null),
            onMapCreated: onMapCreated,
            onStyleLoadedCallback: onStyleLoaded,
          ),
        );

        // Let any startup camera events drain before counting.
        await pumpFor(tester, const Duration(milliseconds: 500));

        Future<void> expectMoveBeforeIdle(
          String label,
          Future<bool?> Function() move,
          CameraPosition target,
        ) async {
          events.clear();
          await pumpUntil(tester, move(), label);
          await pumpUntilValue(
            tester,
            () async => events.contains(null),
            (idle) => idle,
            '$label: onCameraIdle',
          );
          final moves = events.sublist(0, events.indexOf(null));
          expect(moves, isNotEmpty, reason: '$label: onCameraMove');
          expect(
            _isNear(moves.last!, target),
            isTrue,
            reason: '$label: $moves',
          );
        }

        // MapLibre iOS reports no change in progress for these (#1122).
        await expectMoveBeforeIdle(
          'moveCamera',
          () => controller.moveCamera(
            CameraUpdate.newLatLngZoom(const LatLng(46.12, 10.75), 15),
          ),
          const CameraPosition(target: LatLng(46.12, 10.75), zoom: 15),
        );
        await expectMoveBeforeIdle(
          'animateCamera with a zero duration',
          () => controller.animateCamera(
            CameraUpdate.newLatLngZoom(const LatLng(-20, 30), 6),
            duration: Duration.zero,
          ),
          const CameraPosition(target: LatLng(-20, 30), zoom: 6),
        );
      },
    );

    testWidgets(
      'a camera call that cuts an animation short reaches onCameraIdle once',
      (tester) async {
        // As on Android, the camera goes on moving from the stopped animation
        // into the new move, and onCameraIdle comes once it settles. iOS and
        // web also sent one where the animation stopped (#1152).
        var idles = 0;
        final controller = await pumpMap(
          tester,
          builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
            styleString: offlineStyle,
            initialCameraPosition: const CameraPosition(
              target: LatLng(0, 0),
              zoom: 3,
            ),
            trackCameraPosition: true,
            onCameraIdle: () => idles++,
            onMapCreated: onMapCreated,
            onStyleLoadedCallback: onStyleLoaded,
          ),
        );

        // Let any startup camera events drain before counting.
        await pumpFor(tester, const Duration(milliseconds: 500));

        Future<void> expectOneIdle(
          String label,
          Future<bool?> Function() cut,
        ) async {
          idles = 0;
          final animation = controller.animateCamera(
            CameraUpdate.newLatLngZoom(const LatLng(40, 40), 8),
            duration: const Duration(seconds: 5),
          );
          await pumpFor(tester, const Duration(milliseconds: 300));
          await pumpUntil(tester, cut(), label);
          await pumpUntil(tester, animation, '$label: cut animateCamera');
          await pumpUntilValue(
            tester,
            () async => idles,
            (count) => count > 0,
            '$label: onCameraIdle',
          );
          // Room for an extra onCameraIdle to arrive.
          await pumpFor(tester, const Duration(milliseconds: 500));
          expect(idles, 1, reason: label);
        }

        await expectOneIdle(
          'animateCamera',
          () => controller.animateCamera(
            CameraUpdate.newLatLngZoom(const LatLng(-10, -10), 5),
            duration: const Duration(milliseconds: 500),
          ),
        );
        await expectOneIdle(
          'easeCamera',
          () => controller.easeCamera(
            CameraUpdate.newLatLngZoom(const LatLng(10, 10), 5),
            duration: const Duration(milliseconds: 500),
          ),
        );
        await expectOneIdle(
          'moveCamera',
          () => controller.moveCamera(
            CameraUpdate.newLatLng(const LatLng(-5, -5)),
          ),
        );
      },
    );

    testWidgets('camera calls start a programmatic move', (tester) async {
      // Gestures are not covered: synthetic touches do not reach the iOS map.
      final reasons = <CameraMoveReason>[];
      // The controller's reason at each onCameraMove.
      final reasonsWhileMoving = <CameraMoveReason?>[];
      var idles = 0;
      MapLibreMapController? controller;
      controller = await pumpMap(
        tester,
        builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
          styleString: offlineStyle,
          initialCameraPosition: const CameraPosition(
            target: LatLng(0, 0),
            zoom: 3,
          ),
          trackCameraPosition: true,
          onCameraMoveStarted: reasons.add,
          onCameraMove: (_) =>
              reasonsWhileMoving.add(controller?.cameraMoveReason),
          onCameraIdle: () => idles++,
          onMapCreated: onMapCreated,
          onStyleLoadedCallback: onStyleLoaded,
        ),
      );

      // Let any startup camera events drain before counting.
      await pumpFor(tester, const Duration(milliseconds: 500));

      Future<void> expectProgrammatic(
        String label,
        Future<bool?> Function() move,
      ) async {
        reasons.clear();
        reasonsWhileMoving.clear();
        idles = 0;
        await pumpUntil(tester, move(), label);
        await pumpUntilValue(
          tester,
          () async => idles,
          (count) => count > 0,
          '$label: onCameraIdle',
        );
        expect(reasons, [CameraMoveReason.programmatic], reason: label);
        expect(reasonsWhileMoving, isNotEmpty, reason: label);
        expect(
          reasonsWhileMoving,
          everyElement(CameraMoveReason.programmatic),
          reason: label,
        );
        expect(controller!.cameraMoveReason, isNull, reason: label);
      }

      await expectProgrammatic(
        'animateCamera',
        () => controller!.animateCamera(
          CameraUpdate.newLatLngZoom(const LatLng(10, 10), 5),
          duration: const Duration(milliseconds: 300),
        ),
      );
      await expectProgrammatic(
        'easeCamera',
        () => controller!.easeCamera(
          CameraUpdate.newLatLngZoom(const LatLng(-10, 20), 4),
          duration: const Duration(milliseconds: 300),
        ),
      );
      await expectProgrammatic(
        'moveCamera',
        () => controller!.moveCamera(
          CameraUpdate.newLatLng(const LatLng(5, -5)),
        ),
      );
    });

    testWidgets('without trackCameraPosition only onCameraIdle fires', (
      tester,
    ) async {
      const initial = CameraPosition(target: LatLng(0, 0), zoom: 3);
      final moves = <CameraPosition>[];
      var idles = 0;
      final controller = await pumpMap(
        tester,
        builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
          styleString: offlineStyle,
          initialCameraPosition: initial,
          onCameraMove: moves.add,
          onCameraIdle: () => idles++,
          onMapCreated: onMapCreated,
          onStyleLoadedCallback: onStyleLoaded,
        ),
      );

      await pumpFor(tester, const Duration(milliseconds: 500));
      idles = 0;

      await pumpUntil(
        tester,
        controller.animateCamera(
          CameraUpdate.newLatLngZoom(const LatLng(10, 10), 5),
          duration: const Duration(milliseconds: 300),
        ),
        'animateCamera',
      );
      await pumpUntilValue(
        tester,
        () async => idles,
        (count) => count > 0,
        'onCameraIdle',
      );

      // No position without trackCameraPosition, on web too.
      expect(moves, isEmpty, reason: 'onCameraMove');
      expect(controller.cameraPosition, initial);
    });
  });

  group('projection', () {
    testWidgets('getVisibleRegion matches the camera and the map size', (
      tester,
    ) async {
      final controller = await pumpMap(tester);

      final region = await pumpUntil(
        tester,
        controller.getVisibleRegion(),
        'getVisibleRegion',
      );

      // The map's logical width at zoom 3 spans width / 4096 of the world. The region
      // is geographic, so pixel density does not enter here.
      final expectedSpan = _mapSize / _worldSize(3) * 360;
      final lngSpan = region.northeast.longitude - region.southwest.longitude;
      final latSpan = region.northeast.latitude - region.southwest.latitude;
      expect(lngSpan, closeTo(expectedSpan, expectedSpan * 0.1));
      // Near the equator Mercator barely stretches latitude.
      expect(latSpan, closeTo(expectedSpan, expectedSpan * 0.15));
      final center = LatLng(
        (region.northeast.latitude + region.southwest.latitude) / 2,
        (region.northeast.longitude + region.southwest.longitude) / 2,
      );
      _expectLatLng(center, const LatLng(0, 0), 0.5, 'region center');

      // One zoom level in halves the span.
      await pumpUntil(
        tester,
        controller.moveCamera(CameraUpdate.zoomIn()),
        'moveCamera zoomIn',
      );
      final zoomed = await pumpUntil(
        tester,
        controller.getVisibleRegion(),
        'getVisibleRegion zoomed',
      );
      final zoomedSpan =
          zoomed.northeast.longitude - zoomed.southwest.longitude;
      expect(zoomedSpan, closeTo(lngSpan / 2, lngSpan * 0.05));
    });

    testWidgets('the camera target maps to the view center', (tester) async {
      final controller = await pumpMap(
        tester,
        initialCameraPosition: const CameraPosition(
          target: LatLng(15, 25),
          zoom: 4,
        ),
      );

      final point = await pumpUntil(
        tester,
        controller.toScreenLocation(const LatLng(15, 25)),
        'toScreenLocation',
      );
      expect(point.x, closeTo(_mapSize / 2, 2), reason: '$point');
      expect(point.y, closeTo(_mapSize / 2, 2), reason: '$point');

      final center = await pumpUntil(
        tester,
        controller.toLatLng(const Point(_mapSize / 2, _mapSize / 2)),
        'toLatLng',
      );
      _expectLatLng(center, const LatLng(15, 25), 0.05, 'view center');
    });

    testWidgets('a point east of the center is right of the view center', (
      tester,
    ) async {
      final controller = await pumpMap(tester);

      // 50 logical pixels at zoom 3 on the equator.
      final dLng = 50 / _worldSize(3) * 360;
      final point = await pumpUntil(
        tester,
        controller.toScreenLocation(LatLng(0, dLng)),
        'toScreenLocation',
      );
      expect(point.x, closeTo(_mapSize / 2 + 50, 2), reason: '$point');
      expect(point.y, closeTo(_mapSize / 2, 2), reason: '$point');
    });

    testWidgets('toScreenLocation and toLatLng round trip', (tester) async {
      final controller = await pumpMap(tester);
      const coordinates = [
        LatLng(0, 0),
        LatLng(5, 5),
        LatLng(-8, 12),
        LatLng(10, -15),
      ];

      for (final latLng in coordinates) {
        final point = await pumpUntil(
          tester,
          controller.toScreenLocation(latLng),
          'toScreenLocation $latLng',
        );
        final back = await pumpUntil(
          tester,
          controller.toLatLng(point),
          'toLatLng $point',
        );
        // Web rounds to whole pixels, about 0.09 degrees at zoom 3.
        _expectLatLng(back, latLng, 0.2, 'round trip of $latLng');
      }
    });

    testWidgets('toScreenLocationBatch agrees with toScreenLocation', (
      tester,
    ) async {
      final controller = await pumpMap(tester);
      const coordinates = [
        LatLng(0, 0),
        LatLng(5, 5),
        LatLng(-8, 12),
        LatLng(10, -15),
      ];

      final batch = await pumpUntil(
        tester,
        controller.toScreenLocationBatch(coordinates),
        'toScreenLocationBatch',
      );
      expect(batch, hasLength(coordinates.length));
      for (var i = 0; i < coordinates.length; i++) {
        final single = await pumpUntil(
          tester,
          controller.toScreenLocation(coordinates[i]),
          'toScreenLocation ${coordinates[i]}',
        );
        expect(batch[i].x, closeTo(single.x, 1), reason: '${coordinates[i]}');
        expect(batch[i].y, closeTo(single.y, 1), reason: '${coordinates[i]}');
      }
    });

    testWidgets('toScreenLocationBatch answers an empty list with an empty '
        'list', (tester) async {
      // iOS crashed on it.
      final controller = await pumpMap(tester);

      final batch = await pumpUntil(
        tester,
        controller.toScreenLocationBatch(const []),
        'toScreenLocationBatch of no coordinates',
      );
      expect(batch, isEmpty);
    });

    testWidgets('getMetersPerPixelAtLatitude follows web mercator', (
      tester,
    ) async {
      final controller = await pumpMap(tester);

      Future<double> metersPerPixel(double latitude) => pumpUntil(
        tester,
        controller.getMetersPerPixelAtLatitude(latitude),
        'getMetersPerPixelAtLatitude $latitude',
      );

      final equator = await metersPerPixel(0);
      // Per logical pixel on every platform.
      final expected = _earthCircumference / _worldSize(3);
      expect(equator, closeTo(expected, expected * 0.02));

      // cos(60) = 0.5.
      final sixty = await metersPerPixel(60);
      expect(sixty, closeTo(equator / 2, equator * 0.02));

      // Two zoom levels in, a pixel covers a quarter of the ground.
      await pumpUntil(
        tester,
        controller.moveCamera(CameraUpdate.zoomTo(5)),
        'moveCamera zoomTo',
      );
      final zoomed = await metersPerPixel(0);
      expect(zoomed, lessThan(equator));
      expect(zoomed, closeTo(equator / 4, equator * 0.01));
    });

    testWidgets('getMetersPerPixelAtLatitude ignores the tilt', (tester) async {
      final controller = await pumpMap(tester);

      Future<double> metersPerPixel(double latitude) => pumpUntil(
        tester,
        controller.getMetersPerPixelAtLatitude(latitude),
        'getMetersPerPixelAtLatitude $latitude',
      );

      final equator = await metersPerPixel(0);
      final north = await metersPerPixel(70);
      expect(north, closeTo(equator * cos(70 * pi / 180), equator * 0.01));

      // Tilted, 70 degrees north is far off the view, past its top edge.
      await pumpUntil(
        tester,
        controller.moveCamera(CameraUpdate.tiltTo(60)),
        'moveCamera tiltTo 60',
      );
      expect(await metersPerPixel(0), closeTo(equator, equator * 0.001));
      expect(await metersPerPixel(70), closeTo(north, north * 0.001));
    });

    testWidgets('getVisibleRegion crosses the antimeridian with the view', (
      tester,
    ) async {
      final controller = await pumpMap(
        tester,
        initialCameraPosition: const CameraPosition(
          target: LatLng(0, 179),
          zoom: 3,
        ),
      );

      final region = await pumpUntil(
        tester,
        controller.getVisibleRegion(),
        'getVisibleRegion',
      );
      // The view spans 179 plus or minus this, so its east edge is past 180
      // and reads within -180 and 180: east of the west edge on the map, but
      // a smaller number.
      final halfSpan = _mapSize / 2 / _worldSize(3) * 360;
      expect(
        region.southwest.longitude,
        closeTo(179 - halfSpan, 0.5),
        reason: '$region',
      );
      expect(
        region.northeast.longitude,
        closeTo(179 + halfSpan - 360, 0.5),
        reason: '$region',
      );
    });
  });

  group('content insets', () {
    for (final animated in [false, true]) {
      testWidgets('updateContentInsets with animated $animated keeps the '
          'target and draws it in the middle of the insets', (tester) async {
        final controller = await pumpMap(
          tester,
          initialCameraPosition: const CameraPosition(
            target: LatLng(10, 20),
            zoom: 4,
          ),
        );

        await pumpUntil(
          tester,
          controller.updateContentInsets(
            const EdgeInsets.only(top: 100, left: 60),
            animated,
          ),
          'updateContentInsets',
        );

        // The insets leave a 240 x 200 area from (60, 100) to (300, 300),
        // centered at (180, 200).
        await pumpUntilValue(
          tester,
          () => controller.toScreenLocation(const LatLng(10, 20)),
          (point) => (point.x - 180).abs() < 2 && (point.y - 200).abs() < 2,
          'target in the middle of the insets',
        );
        final camera = await _queryCamera(tester, controller);
        _expectLatLng(camera.target, const LatLng(10, 20), 0.01, 'target');
        expect(camera.zoom, closeTo(4, 0.01));

        // The camera target stays the coordinate there.
        final center = await pumpUntil(
          tester,
          controller.toLatLng(const Point(180, 200)),
          'toLatLng middle of the insets',
        );
        _expectLatLng(center, const LatLng(10, 20), 0.05, 'inset center');
      });
    }
  });

  group('camera limits', () {
    testWidgets('setCameraBounds fits the bounds', (tester) async {
      final controller = await pumpMap(
        tester,
        initialCameraPosition: const CameraPosition(
          target: LatLng(40, 60),
          zoom: 2,
        ),
      );

      // Like every other controller call, the future must complete.
      await pumpUntil(
        tester,
        controller.setCameraBounds(
          west: -10,
          north: 10,
          south: -10,
          east: 10,
          padding: 20,
        ),
        'setCameraBounds',
      );

      // The fit is animated on every platform, so poll for it.
      final camera = await pumpUntilValue(
        tester,
        () => _queryCamera(tester, controller),
        (camera) =>
            camera.target.latitude.abs() < 0.1 &&
            camera.target.longitude.abs() < 0.1,
        'camera centered on the bounds',
      );
      final region = await pumpUntil(
        tester,
        controller.getVisibleRegion(),
        'getVisibleRegion',
      );
      expect(
        region.contains(const LatLng(-10, -10)),
        isTrue,
        reason: '$region',
      );
      expect(region.contains(const LatLng(10, 10)), isTrue, reason: '$region');
      // Fitted, not merely contained: 20 degrees in the map minus 20 logical
      // pixels of padding on each side.
      final fitZoom = log((_mapSize - 40) * 360 / (20 * 512)) / ln2;
      expect(camera.zoom, closeTo(fitZoom, 0.4));
    });

    testWidgets('setCameraBounds padding adds to the content insets', (
      tester,
    ) async {
      final controller = await pumpMap(tester);
      await pumpUntil(
        tester,
        controller.updateContentInsets(const EdgeInsets.only(bottom: 100)),
        'updateContentInsets',
      );
      await pumpUntil(
        tester,
        controller.setCameraBounds(
          west: -10,
          north: 10,
          south: -10,
          east: 10,
          padding: 20,
        ),
        'setCameraBounds',
      );

      Future<Point<num>> screen(LatLng point) => pumpUntil(
        tester,
        controller.toScreenLocation(point),
        'toScreenLocation $point',
      );
      // The inset and the padding leave a 260 x 160 area from (20, 20) to
      // (280, 180), centered at (150, 100). The height limits the fit. The
      // center is there from the start, so wait for the animated zoom too.
      await pumpUntilValue(
        tester,
        () async => (
          center: await controller.toScreenLocation(const LatLng(0, 0)),
          north: await controller.toScreenLocation(const LatLng(10, 0)),
        ),
        (points) =>
            (points.center.x - 150).abs() < 3 &&
            (points.center.y - 100).abs() < 3 &&
            (points.north.y - 20).abs() < 3,
        'bounds fitted to the padded area',
      );
      final south = await screen(const LatLng(-10, 0));
      expect(south.y, closeTo(180, 3), reason: 'south edge $south');

      // The inset is still on after the fit and the padding is not: a later
      // target lands at the center of the inset area.
      await pumpUntil(
        tester,
        controller.moveCamera(CameraUpdate.newLatLng(const LatLng(5, 5))),
        'moveCamera newLatLng',
      );
      final target = await screen(const LatLng(5, 5));
      expect(target.x, closeTo(150, 2), reason: '$target');
      expect(target.y, closeTo(100, 2), reason: '$target');
    });

    testWidgets('minMaxZoomPreference clamps camera moves', (tester) async {
      final controller = await pumpMap(
        tester,
        builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
          styleString: offlineStyle,
          initialCameraPosition: const CameraPosition(
            target: LatLng(0, 0),
            zoom: 3,
          ),
          minMaxZoomPreference: const MinMaxZoomPreference(2, 6),
          onMapCreated: onMapCreated,
          onStyleLoadedCallback: onStyleLoaded,
        ),
      );

      await pumpUntil(
        tester,
        controller.moveCamera(CameraUpdate.zoomTo(10)),
        'moveCamera zoomTo 10',
      );
      var camera = await _queryCamera(tester, controller);
      expect(camera.zoom, closeTo(6, 0.05), reason: 'clamped to max');

      await pumpUntil(
        tester,
        controller.moveCamera(CameraUpdate.zoomTo(0)),
        'moveCamera zoomTo 0',
      );
      camera = await _queryCamera(tester, controller);
      expect(camera.zoom, closeTo(2, 0.05), reason: 'clamped to min');
    });

    testWidgets('cameraTargetBounds keeps the target inside the bounds', (
      tester,
    ) async {
      final bounds = LatLngBounds(
        southwest: const LatLng(-10, -10),
        northeast: const LatLng(10, 10),
      );
      final controller = await pumpMap(
        tester,
        builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
          styleString: offlineStyle,
          initialCameraPosition: const CameraPosition(
            target: LatLng(0, 0),
            zoom: 5,
          ),
          cameraTargetBounds: CameraTargetBounds(bounds),
          onMapCreated: onMapCreated,
          onStyleLoadedCallback: onStyleLoaded,
        ),
      );

      await pumpUntil(
        tester,
        controller.moveCamera(CameraUpdate.newLatLng(const LatLng(40, 40))),
        'moveCamera outside the bounds',
      );

      // The bounds bound the target on every platform, so it ends up inside.
      // camera_target_bounds_test.dart checks where exactly.
      final camera = await pumpUntilValue(
        tester,
        () => _queryCamera(tester, controller),
        (camera) => _within(camera.target, bounds, 0.1),
        'camera target inside the bounds',
      );
      // It did move toward the requested target rather than stay put.
      expect(
        camera.target.latitude,
        greaterThan(1),
        reason: '${camera.target}',
      );
      expect(
        camera.target.longitude,
        greaterThan(1),
        reason: '${camera.target}',
      );
    });
  });

  // A camera call on a map without a size aborted the app on iOS: the
  // projection of a 0x0 view yields NaN (#819). There the calls that move the
  // camera wait for the view to have a size. The Android SDK and web lay a
  // map out differently, so these run on iOS, and with the FFI engine, which
  // waits as iOS does on every platform.
  group('a map without a size', () {
    final skip =
        testPlatform != TestPlatform.ios && !const bool.fromEnvironment('FFI');

    testWidgets('runs the calls that move the camera once it has one', (
      tester,
    ) async {
      final size = ValueNotifier(Size.zero);
      addTearDown(size.dispose);
      final controller = await pumpMap(
        tester,
        resizableSize: size,
        initialCameraPosition: const CameraPosition(
          target: LatLng(40, 60),
          zoom: 2,
        ),
      );

      // Insets first: on iOS a change of insets stops a camera animation.
      final insets = controller.updateContentInsets(const EdgeInsets.all(4));
      final bounds = controller.setCameraBounds(
        west: -10,
        north: 10,
        south: -10,
        east: 10,
        padding: 20,
      );
      var done = 0;
      // The calls are awaited below, which reports an error.
      insets.whenComplete(() => done++).ignore();
      bounds.whenComplete(() => done++).ignore();
      await pumpFor(tester, const Duration(milliseconds: 300));
      expect(done, 0, reason: 'the calls wait for a size');
      size.value = const Size(_mapSize, _mapSize);

      await pumpUntil(tester, insets, 'updateContentInsets');
      await pumpUntil(tester, bounds, 'setCameraBounds');
      await pumpUntilValue(
        tester,
        () => _queryCamera(tester, controller),
        (camera) =>
            camera.target.latitude.abs() < 0.5 &&
            camera.target.longitude.abs() < 0.5,
        'camera centered on the bounds',
      );
    }, skip: skip);

    // Only the options that move the camera wait, so the others keep their
    // place among the calls made after them.
    testWidgets('applies an option that does not move the camera at once', (
      tester,
    ) async {
      final size = ValueNotifier(Size.zero);
      addTearDown(size.dispose);
      final controller = await pumpMap(tester, resizableSize: size);

      // The map never gets a size here, so a call that waited for one would
      // time out.
      await pumpUntil(
        tester,
        controller.setSymbolPlacementTransitionsEnabled(false),
        'setSymbolPlacementTransitionsEnabled on a map without a size',
        timeout: const Duration(seconds: 5),
      );
      await pumpUntil(
        tester,
        controller.addGeoJsonSource('points', pointCollection()),
        'addGeoJsonSource on a map without a size',
        timeout: const Duration(seconds: 5),
      );
    }, skip: skip);

    // takeSnapshot draws with the map's camera. Until the view has a size,
    // initialCameraPosition is still to be applied, so the snapshot has to
    // wait for it, or it shows the camera the view starts with: the whole
    // world at zoom 0. The middle pixel tells the two cameras apart.
    testWidgets('takes a snapshot showing the initial camera once it has one', (
      tester,
    ) async {
      final size = ValueNotifier(Size.zero);
      addTearDown(size.dispose);
      // A red square around the initial camera's target. At zoom 2, centred
      // on the target, it covers the middle of a 64 x 64 snapshot. The camera
      // the view starts with is zoom 0 centred on (0, 0): there the square
      // lies outside the snapshot, and the middle is the grey background.
      const target = LatLng(40, 60);
      final controller = await pumpMap(
        tester,
        resizableSize: size,
        styleString: _styleWithSquare(target, halfSide: 5, color: '#ff0000'),
        initialCameraPosition: const CameraPosition(target: target, zoom: 2),
      );

      final snapshot = controller.takeSnapshot(width: 64, height: 64);
      await pumpFor(tester, const Duration(milliseconds: 300));
      size.value = const Size(_mapSize, _mapSize);

      final png = await pumpUntil(tester, snapshot, 'takeSnapshot');
      final middle = await _middlePixel(png);
      expect(middle.red, 255, reason: 'middle pixel $middle');
      expect(middle.green, 0, reason: 'middle pixel $middle');
      expect(middle.blue, 0, reason: 'middle pixel $middle');
    }, skip: skip);

    testWidgets('fails a waiting call with MAP_DISPOSED when it goes away', (
      tester,
    ) async {
      final size = ValueNotifier(Size.zero);
      addTearDown(size.dispose);
      final controller = await pumpMap(tester, resizableSize: size);

      final move = controller.moveCamera(CameraUpdate.zoomTo(5));
      // The FFI engine fails the call while the map is torn down, before the
      // check below listens: keep that from counting as an uncaught error.
      // The check still gets the error.
      move.ignore();
      await pumpFor(tester, const Duration(milliseconds: 300));
      await tester.pumpWidget(const SizedBox());

      await expectPlatformError(
        tester,
        move,
        'moveCamera on a disposed map without a size',
        code: 'MAP_DISPOSED',
      );
    }, skip: skip);
  });
}

/// A style like [offlineStyle], with a filled square of [color] added:
/// [halfSide] degrees each way from [center].
String _styleWithSquare(
  LatLng center, {
  required double halfSide,
  required String color,
}) {
  final west = center.longitude - halfSide;
  final east = center.longitude + halfSide;
  final south = center.latitude - halfSide;
  final north = center.latitude + halfSide;
  return jsonEncode({
    'version': 8,
    'sources': {
      'square': {
        'type': 'geojson',
        'data': {
          'type': 'Feature',
          'geometry': {
            'type': 'Polygon',
            'coordinates': [
              [
                [west, south],
                [east, south],
                [east, north],
                [west, north],
                [west, south],
              ],
            ],
          },
        },
      },
    },
    'layers': [
      {
        'id': backgroundLayerId,
        'type': 'background',
        'paint': {'background-color': '#dddddd'},
      },
      {
        'id': 'square',
        'type': 'fill',
        'source': 'square',
        'paint': {'fill-color': color},
      },
    ],
  });
}

/// The red, green and blue of the pixel in the middle of a PNG, each 0 to 255.
Future<({int red, int green, int blue})> _middlePixel(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  codec.dispose();
  final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  final offset = ((image.height ~/ 2) * image.width + image.width ~/ 2) * 4;
  image.dispose();
  return (
    red: data.getUint8(offset),
    green: data.getUint8(offset + 1),
    blue: data.getUint8(offset + 2),
  );
}

/// Reads the live camera, failing if the platform has none.
Future<CameraPosition> _queryCamera(
  WidgetTester tester,
  MapLibreMapController controller,
) async {
  final camera = await pumpUntil(
    tester,
    controller.queryCameraPosition(),
    'queryCameraPosition',
  );
  expect(camera, isNotNull, reason: 'queryCameraPosition');
  return camera!;
}

/// Moves the camera 40 degrees east with [move] and records, for each
/// onCameraMove, the share of [duration] gone by and the share of the way
/// covered.
Future<List<(double, double)>> _recordWay(
  WidgetTester tester,
  Duration duration,
  Future<bool?> Function(MapLibreMapController, CameraUpdate) move,
) async {
  const end = 40.0;
  final samples = <(double, double)>[];
  final clock = Stopwatch();
  final controller = await pumpMap(
    tester,
    builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
      styleString: offlineStyle,
      initialCameraPosition: const CameraPosition(
        target: LatLng(0, 0),
        zoom: 3,
      ),
      trackCameraPosition: true,
      onCameraMove: (position) {
        if (!clock.isRunning) return;
        samples.add((
          clock.elapsedMicroseconds / duration.inMicroseconds,
          position.target.longitude / end,
        ));
      },
      onMapCreated: onMapCreated,
      onStyleLoadedCallback: onStyleLoaded,
    ),
  );
  await pumpFor(tester, const Duration(milliseconds: 500));

  clock.start();
  await pumpUntil(
    tester,
    move(controller, CameraUpdate.newLatLng(const LatLng(0, end))),
    'camera call',
  );
  clock.stop();
  return samples;
}

/// The control points of the cubic Bezier easeCamera eases along with
/// [interpolation] for a set duration.
(double, double, double, double) _easeCameraCurve(
  CameraAnimationInterpolation? interpolation,
) {
  if (interpolation == CameraAnimationInterpolation.linear) return (0, 0, 1, 1);
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    // MapLibre Android offers linear or MapLibre Native's own easing only.
    return (0, 0, 0.25, 1);
  }
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    // MapLibre iOS only eases along curves starting with (0, 0): none eases
    // both in and out, so that one falls back to the Android curve.
    return switch (interpolation) {
      CameraAnimationInterpolation.easeOut => (0, 0, 0.58, 1),
      CameraAnimationInterpolation.fastOutLinearIn => (0, 0, 0.4, 0),
      _ => (0, 0, 0.25, 1),
    };
  }
  // The desktop has no SDK to match: it eases along each curve exactly, and
  // along MapLibre Native's own curve when given none.
  final desktop =
      !kIsWeb &&
      const [
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      ].contains(defaultTargetPlatform);
  return switch (interpolation) {
    null when desktop => (0, 0, 0.25, 1),
    // maplibre-gl-js eases with its own default curve when given none.
    null => (0.25, 0.1, 0.25, 1),
    CameraAnimationInterpolation.easeInOut => (0.42, 0, 0.58, 1),
    CameraAnimationInterpolation.easeOut => (0, 0, 0.58, 1),
    CameraAnimationInterpolation.fastOutLinearIn => (0.4, 0, 1, 1),
    CameraAnimationInterpolation.linear => (0, 0, 1, 1),
  };
}

/// The share of the way [curve] covers at [time], a share of the duration.
double _cubicBezier(double time, (double, double, double, double) curve) {
  final (x1, y1, x2, y2) = curve;
  double at(double t, double a, double b) =>
      3 * a * t * (1 - t) * (1 - t) + 3 * b * t * t * (1 - t) + t * t * t;
  var low = 0.0;
  var high = 1.0;
  for (var i = 0; i < 40; i++) {
    final t = (low + high) / 2;
    if (at(t, x1, x2) < time) {
      low = t;
    } else {
      high = t;
    }
  }
  return at((low + high) / 2, y1, y2);
}

/// The share of the way at [time] in [samples] of (time, way), read on the
/// line between the samples around it.
double _progressAt(List<(double, double)> samples, double time) {
  var before = (0.0, 0.0);
  for (final sample in samples) {
    if (sample.$1 >= time) {
      final span = sample.$1 - before.$1;
      if (span <= 0) return sample.$2;
      return before.$2 + (sample.$2 - before.$2) * (time - before.$1) / span;
    }
    before = sample;
  }
  return before.$2;
}

bool _isNear(CameraPosition camera, CameraPosition target) =>
    (camera.target.latitude - target.target.latitude).abs() < 0.05 &&
    (camera.target.longitude - target.target.longitude).abs() < 0.05 &&
    (camera.zoom - target.zoom).abs() < 0.05;

bool _within(LatLng point, LatLngBounds bounds, double tolerance) =>
    point.latitude >= bounds.southwest.latitude - tolerance &&
    point.latitude <= bounds.northeast.latitude + tolerance &&
    point.longitude >= bounds.southwest.longitude - tolerance &&
    point.longitude <= bounds.northeast.longitude + tolerance;

void _expectLatLng(
  LatLng actual,
  LatLng expected,
  double tolerance,
  String label,
) {
  expect(
    actual.latitude,
    closeTo(expected.latitude, tolerance),
    reason: '$label latitude ($actual)',
  );
  expect(
    actual.longitude,
    closeTo(expected.longitude, tolerance),
    reason: '$label longitude ($actual)',
  );
}
