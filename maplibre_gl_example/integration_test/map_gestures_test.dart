// Integration tests for the gestures that move the camera: a double tap, a
// long press, a two-finger tilt, the mouse wheel and the trackpad.
//
// The touches run on Android and with the FFI engine, where synthesized
// pointers reach the map; the iOS SDK's recognizers and GL JS never see them.
// The mouse wheel and the trackpad run with the FFI engine only: they arrive
// as Flutter pointer signals and pan-zoom events, which only the FFI engine's
// gesture handling, written in Flutter, receives.
//
// Run on an Android device or emulator:
//   flutter test integration_test/map_gestures_test.dart -d <device>
// Run with the FFI engine, on macOS for example:
//   flutter test integration_test/map_gestures_test.dart -d macos \
//     --dart-define=FFI=true
import 'dart:developer' show Timeline;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'support/finger.dart';
import 'support/map_harness.dart';

const _zoom = 3.0;

/// Long enough for an eased zoom, a tilt or a glide to finish.
const _settle = Duration(seconds: 1);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('double tap', () {
    testWidgets('zooms in by one level', (tester) async {
      final map = await _pumpMap(tester);

      await _doubleTap(tester, map.center);

      final camera = await _camera(tester, map.controller);
      expect(camera.zoom, closeTo(_zoom + 1, 0.1));
    }, skip: !touchesReachMap);

    testWidgets('does nothing with doubleClickZoomEnabled false', (
      tester,
    ) async {
      final map = await _pumpMap(tester, doubleClickZoom: false);

      await _doubleTap(tester, map.center);

      final camera = await _camera(tester, map.controller);
      expect(camera.zoom, closeTo(_zoom, 0.01));
    }, skip: !touchesReachMap);
  });

  testWidgets('a long press reports onMapLongClick at the point', (
    tester,
  ) async {
    final map = await _pumpMap(tester);

    final finger = Finger(tester);
    await finger.down(map.center);
    await pumpFor(tester, const Duration(milliseconds: 800));
    await finger.up();
    await pumpFor(tester, const Duration(milliseconds: 300));

    expect(map.longClicks, hasLength(1));
    expect(map.longClicks.single.latitude, closeTo(0, 1));
    expect(map.longClicks.single.longitude, closeTo(0, 1));
  }, skip: !touchesReachMap);

  group('two fingers dragged up side by side', () {
    testWidgets('tilt the map', (tester) async {
      final map = await _pumpMap(tester);

      await _twoFingerDrag(tester, map.center, const Offset(0, -4));

      final camera = await _camera(tester, map.controller);
      expect(camera.tilt, greaterThan(10));
    }, skip: !touchesReachMap);

    testWidgets('leave the pitch alone with tiltGesturesEnabled false', (
      tester,
    ) async {
      final map = await _pumpMap(tester, tilt: false);

      await _twoFingerDrag(tester, map.center, const Offset(0, -4));

      final camera = await _camera(tester, map.controller);
      expect(camera.tilt, closeTo(0, 0.01));
    }, skip: !touchesReachMap);
  });

  group('mouse wheel', () {
    testWidgets('zooms in and out around the cursor', (tester) async {
      final map = await _pumpMap(tester);
      final mouse = TestPointer(90, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(map.center));

      // About three notches up: one level, the most a scroll zooms.
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, -150)));
      await pumpFor(tester, _settle);
      expect(
        (await _camera(tester, map.controller)).zoom,
        closeTo(_zoom + 1, 0.1),
      );

      // Half as far down: half a level out.
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 75)));
      await pumpFor(tester, _settle);
      expect(
        (await _camera(tester, map.controller)).zoom,
        closeTo(_zoom + 0.5, 0.1),
      );
    }, skip: !usesFfi);

    testWidgets('does nothing with zoomGesturesEnabled false', (tester) async {
      final map = await _pumpMap(tester, zoom: false);
      final mouse = TestPointer(91, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(map.center));

      await tester.sendEventToBinding(mouse.scroll(const Offset(0, -150)));
      await pumpFor(tester, _settle);

      expect(
        (await _camera(tester, map.controller)).zoom,
        closeTo(_zoom, 0.01),
      );
    }, skip: !usesFfi);
  });

  testWidgets('a vertical trackpad scroll pans the map and never tilts it', (
    tester,
  ) async {
    final map = await _pumpMap(tester);
    final trackpad = TestPointer(92, PointerDeviceKind.trackpad);

    await tester.sendEventToBinding(trackpad.panZoomStart(map.center));
    for (var i = 1; i <= 10; i++) {
      await tester.sendEventToBinding(
        trackpad.panZoomUpdate(map.center, pan: Offset(0, -12.0 * i)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.sendEventToBinding(trackpad.panZoomEnd());
    await pumpFor(tester, _settle);

    final camera = await _camera(tester, map.controller);
    expect(camera.tilt, closeTo(0, 0.01));
    // Pushing the map up brings the south into view.
    expect(camera.target.latitude, lessThan(-5));
  }, skip: !usesFfi);
}

class _MapProbe {
  _MapProbe(this.controller, this.center, this.longClicks);

  final MapLibreMapController controller;

  /// The middle of the map widget, where the camera's target is drawn.
  final Offset center;
  final List<LatLng> longClicks;
}

Future<_MapProbe> _pumpMap(
  WidgetTester tester, {
  bool doubleClickZoom = true,
  bool tilt = true,
  bool zoom = true,
}) async {
  final longClicks = <LatLng>[];
  final controller = await pumpMap(
    tester,
    builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
      styleString: offlineStyle,
      initialCameraPosition: const CameraPosition(
        target: LatLng(0, 0),
        zoom: _zoom,
      ),
      doubleClickZoomEnabled: doubleClickZoom,
      tiltGesturesEnabled: tilt,
      zoomGesturesEnabled: zoom,
      onMapLongClick: (_, latLng) => longClicks.add(latLng),
      onMapCreated: onMapCreated,
      onStyleLoadedCallback: onStyleLoaded,
    ),
  );
  return _MapProbe(
    controller,
    tester.getCenter(find.byType(MapLibreMap)),
    longClicks,
  );
}

Future<CameraPosition> _camera(
  WidgetTester tester,
  MapLibreMapController controller,
) async {
  final camera = await pumpUntil<CameraPosition?>(
    tester,
    controller.queryCameraPosition(),
    'queryCameraPosition',
  );
  return camera!;
}

/// Two taps at [at], close enough in time and place to make a double tap,
/// then the time the zoom takes.
Future<void> _doubleTap(WidgetTester tester, Offset at) async {
  final finger = Finger(tester);
  await finger.down(at);
  await finger.up();
  await tester.pump(const Duration(milliseconds: 80));
  await finger.down(at);
  await finger.up();
  await pumpFor(tester, _settle);
}

/// Two fingers 60 logical pixels apart around [center], moved together by
/// [step] thirty times, then lifted. The fingers move one after the other,
/// so a step is kept small: a larger one would tilt the line between them
/// enough to read as a twist.
Future<void> _twoFingerDrag(
  WidgetTester tester,
  Offset center,
  Offset step,
) async {
  Duration now() => Duration(microseconds: Timeline.now);
  final left = await tester.createGesture();
  final right = await tester.createGesture();
  await left.down(center - const Offset(30, 0), timeStamp: now());
  await right.down(center + const Offset(30, 0), timeStamp: now());
  await tester.pump(const Duration(milliseconds: 16));
  for (var i = 0; i < 30; i++) {
    await left.moveBy(step, timeStamp: now());
    await right.moveBy(step, timeStamp: now());
    await tester.pump(const Duration(milliseconds: 16));
  }
  await left.up(timeStamp: now());
  await right.up(timeStamp: now());
  await pumpFor(tester, _settle);
}
