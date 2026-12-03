// Integration tests for whole-style and miscellaneous map calls.
//
// Covered: replacing the style at runtime (setStyle and a new styleString on
// a rebuilt widget), reading it back (getStyle), image sources and image
// layers, the style root objects (light, sky, terrain, projection, global
// state), snapshots, the rendering controls (max fps, pause and resume),
// telemetry, map language, the wait helpers, clearing the ambient cache and
// forcing the map offline.
//
// Each of these either reloads the native style, reads it back from the
// renderer or talks to the platform's file source, so none of it can be
// checked against a mock: a real map has to be on screen.
//
// The style assets of the example app (assets/*.json) all point at remote
// tiles, glyphs or PMTiles, so loading a style from an asset path is not
// covered here: it would make the run depend on the network.
//
// Run on Android or iOS:
//   flutter test integration_test/style_misc_test.dart -d <device id>
//
// Run on Chrome (with chromedriver on :4444):
//   flutter drive \
//     --driver=test_driver/integration_test.dart \
//     --target=integration_test/style_misc_test.dart \
//     -d chrome
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'support/map_harness.dart';

const _secondBackgroundId = 'second-background';
const _secondSourceId = 'second-source';
const _secondLayerId = 'second-points';

/// A second offline style, different from [offlineStyle] in every id, so a
/// test can tell which of the two is loaded.
final String _secondStyle = jsonEncode({
  'version': 8,
  'name': 'integration-test-second',
  'sources': {
    _secondSourceId: {'type': 'geojson', 'data': pointCollection()},
  },
  'layers': [
    {
      'id': _secondBackgroundId,
      'type': 'background',
      'paint': {'background-color': '#88aacc'},
    },
    {'id': _secondLayerId, 'type': 'circle', 'source': _secondSourceId},
  ],
});

/// Corners of an image source a few degrees around the camera target.
const _quad = LatLngQuad(
  topLeft: LatLng(2, -2),
  topRight: LatLng(2, 2),
  bottomRight: LatLng(-2, 2),
  bottomLeft: LatLng(-2, -2),
);

const _movedQuad = LatLngQuad(
  topLeft: LatLng(4, -4),
  topRight: LatLng(4, 4),
  bottomRight: LatLng(-4, 4),
  bottomLeft: LatLng(-4, -4),
);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('setStyle replaces the whole style and reports a new load', (
    tester,
  ) async {
    final loads = _StyleLoads();
    final controller = await pumpMap(
      tester,
      builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
        styleString: offlineStyle,
        initialCameraPosition: const CameraPosition(
          target: LatLng(0, 0),
          zoom: 3,
        ),
        onMapCreated: onMapCreated,
        onStyleLoadedCallback: () {
          onStyleLoaded();
          loads.onLoaded();
        },
      ),
    );
    expect(loads.count, 1);

    // Runtime additions belong to the style they were added to, so the new
    // style must not inherit them.
    await pumpUntil(
      tester,
      controller.addGeoJsonSource('probe', pointCollection()),
      'addGeoJsonSource',
    );
    await pumpUntil(
      tester,
      controller.addCircleLayer(
        'probe',
        'probe-circles',
        const CircleLayerProperties(circleColor: '#ff0000'),
      ),
      'addCircleLayer',
    );

    final reloaded = loads.next;
    await pumpUntil(tester, controller.setStyle(_secondStyle), 'setStyle');
    await pumpUntil(tester, reloaded, 'onStyleLoaded after setStyle');
    expect(loads.count, 2);

    final layerIds = await pumpUntil(
      tester,
      controller.getLayerIds(),
      'getLayerIds',
    );
    expect(layerIds, containsAll([_secondBackgroundId, _secondLayerId]));
    expect(layerIds, isNot(contains(backgroundLayerId)));
    expect(layerIds, isNot(contains('probe-circles')));

    final sourceIds = await pumpUntil(
      tester,
      controller.getSourceIds(),
      'getSourceIds',
    );
    expect(sourceIds, contains(_secondSourceId));
    expect(sourceIds, isNot(contains('probe')));
  });

  testWidgets('getStyle returns the loaded style as JSON', (tester) async {
    final loads = _StyleLoads();
    final controller = await pumpMap(
      tester,
      builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
        styleString: offlineStyle,
        initialCameraPosition: const CameraPosition(
          target: LatLng(0, 0),
          zoom: 3,
        ),
        onMapCreated: onMapCreated,
        onStyleLoadedCallback: () {
          onStyleLoaded();
          loads.onLoaded();
        },
      ),
    );

    final initial = await _readStyle(tester, controller);
    expect(initial['version'], 8);
    expect(_layerIdsOf(initial), contains(backgroundLayerId));

    // After a swap the answer follows the style on screen, not the first one.
    final reloaded = loads.next;
    await pumpUntil(tester, controller.setStyle(_secondStyle), 'setStyle');
    await pumpUntil(tester, reloaded, 'onStyleLoaded after setStyle');

    final swapped = await _readStyle(tester, controller);
    expect(
      _layerIdsOf(swapped),
      containsAll([_secondBackgroundId, _secondLayerId]),
    );
    expect(_layerIdsOf(swapped), isNot(contains(backgroundLayerId)));
  });

  testWidgets('image sources and image layers: add, update, order, remove', (
    tester,
  ) async {
    final controller = await pumpMap(tester);
    final first = await _loadPng(tester, 'assets/sydney0.png');
    final second = await _loadPng(tester, 'assets/sydney1.png');

    await pumpUntil(
      tester,
      controller.addImageSource('image', first, _quad),
      'addImageSource',
    );
    expect(
      await pumpUntil(tester, controller.getSourceIds(), 'getSourceIds'),
      contains('image'),
    );

    // Image and coordinates can each be replaced on their own.
    await pumpUntil(
      tester,
      controller.updateImageSource('image', second, null),
      'updateImageSource (image)',
    );
    await pumpUntil(
      tester,
      controller.updateImageSource('image', null, _movedQuad),
      'updateImageSource (coordinates)',
    );

    await pumpUntil(
      tester,
      controller.addImageLayer('image-layer', 'image'),
      'addImageLayer',
    );
    // The second and third arguments are the image source and the layer to
    // insert below, whatever their parameter names say.
    await pumpUntil(
      tester,
      controller.addImageLayerBelow('image-below', 'image', 'image-layer'),
      'addImageLayerBelow',
    );

    final layerIds = await pumpUntil(
      tester,
      controller.getLayerIds(),
      'getLayerIds',
    );
    expect(layerIds, containsAll(['image-layer', 'image-below']));
    expect(
      layerIds.indexOf('image-below'),
      lessThan(layerIds.indexOf('image-layer')),
      reason: 'addImageLayerBelow must insert under the given layer',
    );

    // Layers first: a source still in use by a layer cannot be removed.
    await pumpUntil(
      tester,
      controller.removeLayer('image-below'),
      'removeLayer (below)',
    );
    await pumpUntil(
      tester,
      controller.removeLayer('image-layer'),
      'removeLayer',
    );
    await pumpUntil(tester, controller.removeSource('image'), 'removeSource');

    expect(
      await pumpUntil(tester, controller.getLayerIds(), 'getLayerIds'),
      isNot(anyOf(contains('image-layer'), contains('image-below'))),
    );
    expect(
      await pumpUntil(tester, controller.getSourceIds(), 'getSourceIds'),
      isNot(contains('image')),
    );
  });

  testWidgets('setLight takes constants everywhere, expressions on web only', (
    tester,
  ) async {
    final controller = await pumpMap(tester);

    await pumpUntil(
      tester,
      controller.setLight(
        const LightProperties(
          anchor: 'map',
          position: [1.5, 90.0, 80.0],
          color: '#ff0000',
          intensity: 0.4,
        ),
      ),
      'setLight (constants)',
    );

    const expressionLight = LightProperties(
      intensity: [
        'interpolate',
        ['linear'],
        ['zoom'],
        0,
        0.2,
        10,
        0.8,
      ],
    );
    if (testPlatform == TestPlatform.web) {
      await pumpUntil(
        tester,
        controller.setLight(expressionLight),
        'setLight (expression)',
      );
    } else {
      // Documented on setLight: MapLibre Native takes constant values only,
      // so an expression is rejected rather than silently dropped.
      await expectPlatformError(
        tester,
        controller.setLight(expressionLight),
        'setLight (expression)',
        code: 'INVALID_ARGUMENT',
      );
    }
  });

  testWidgets('sky, terrain and projection: web applies them, '
      'native rejects them as unsupported', (tester) async {
    final controller = await pumpMap(tester);

    const sky = SkyProperties(skyColor: '#3366ff', horizonColor: '#ffffff');

    if (testPlatform != TestPlatform.web) {
      // Documented on each call: MapLibre Native has none of these root
      // objects, so Dart refuses before reaching the platform.
      await _expectThrows<UnsupportedError>(
        tester,
        controller.setSky(sky),
        'setSky',
      );
      await _expectThrows<UnsupportedError>(
        tester,
        controller.setTerrain(null),
        'setTerrain(null)',
      );
      await _expectThrows<UnsupportedError>(
        tester,
        controller.setProjection('globe'),
        'setProjection',
      );
      return;
    }

    await pumpUntil(tester, controller.setSky(sky), 'setSky');
    // Null removes the terrain; with none set it must still be accepted.
    await pumpUntil(tester, controller.setTerrain(null), 'setTerrain(null)');

    await pumpUntil(
      tester,
      controller.setProjection('globe'),
      'setProjection(globe)',
    );
    var style = await _readStyle(tester, controller);
    expect((style['projection'] as Map?)?['type'], 'globe');

    await pumpUntil(
      tester,
      controller.setProjection('mercator'),
      'setProjection(mercator)',
    );
    style = await _readStyle(tester, controller);
    expect((style['projection'] as Map?)?['type'], 'mercator');
  });

  testWidgets('global state: set, read back, reset, and drive visibility', (
    tester,
  ) async {
    final controller = await pumpMap(tester);

    await pumpUntil(
      tester,
      controller.setGlobalStateProperty('filter', {
        'kinds': ['park', 'forest'],
        'min': 2,
      }),
      'setGlobalStateProperty(filter)',
    );
    var state = await pumpUntil(
      tester,
      controller.getGlobalState(),
      'getGlobalState',
    );
    expect(state['filter'], {
      'kinds': ['park', 'forest'],
      'min': 2,
    });

    // Null resets to the default of the style's state; this style has none.
    await pumpUntil(
      tester,
      controller.setGlobalStateProperty('filter', null),
      'setGlobalStateProperty(filter, null)',
    );
    state = await pumpUntil(tester, controller.getGlobalState(), 'reset');
    expect(state['filter'], isNull);

    await expectPlatformError(
      tester,
      controller.setGlobalStateProperty('size', double.nan),
      'setGlobalStateProperty(NaN)',
      code: 'INVALID_ARGUMENT',
    );

    // A layer shown or hidden by a switch in the global state.
    await pumpUntil(
      tester,
      controller.addGeoJsonSource('probe', pointCollection()),
      'addGeoJsonSource',
    );
    const hiddenWhenNight = [
      'case',
      [
        'boolean',
        ['global-state', 'night'],
        false,
      ],
      'none',
      'visible',
    ];
    await pumpUntil(
      tester,
      controller.addCircleLayer(
        'probe',
        'probe-circles',
        const CircleLayerProperties(visibility: hiddenWhenNight),
      ),
      'addCircleLayer',
    );
    expect(
      await pumpUntil(
        tester,
        controller.getLayerVisibility('probe-circles'),
        'visible by day',
      ),
      isTrue,
    );

    await pumpUntil(
      tester,
      controller.setGlobalStateProperty('night', true),
      'setGlobalStateProperty(night)',
    );
    await pumpUntilValue(
      tester,
      () => controller.getLayerVisibility('probe-circles'),
      (visible) => visible == false,
      'hidden by night',
    );

    // The expression reads back as an expression, not as what it evaluates
    // to. MapLibre may write it back in its own form, so only its gist is
    // checked.
    final properties = await pumpUntil(
      tester,
      controller.getLayerProperties('probe-circles'),
      'getLayerProperties',
    );
    final visibility = (properties!['layout'] as Map)['visibility'];
    expect(visibility, isA<List<Object?>>());
    expect(jsonEncode(visibility), contains('["global-state","night"]'));

    // Visibility can only read the global state, not feature data.
    await expectPlatformError(
      tester,
      controller.setLayerProperties(
        'probe-circles',
        const CircleLayerProperties(
          visibility: [
            'match',
            ['get', 'kind'],
            'park',
            'none',
            'visible',
          ],
        ),
      ),
      'visibility reading feature data',
      code: 'INVALID_EXPRESSION',
    );
  });

  testWidgets('takeSnapshot returns PNG bytes', (tester) async {
    final controller = await pumpMap(tester);
    // Let the first frames land so the snapshot has something to capture.
    await pumpFor(tester, const Duration(milliseconds: 500));

    final bytes = await pumpUntil(
      tester,
      controller.takeSnapshot(),
      'takeSnapshot',
    );
    expect(bytes.length, greaterThan(8));
    // PNG signature: 0x89 'P' 'N' 'G'.
    expect(bytes.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
  });

  // Skipped on web: readViewPixels reads the native view's pixels and web has
  // no native view; it answers with an error there.
  testWidgets("readViewPixels answers the view's pixels, the right way up", (
    tester,
  ) async {
    if (testPlatform == TestPlatform.web) return;
    // Four quadrants in four colours, so the pixels read back prove more than
    // "not black": every colour has three distinct channel values, so a BGRA
    // or ARGB read fails; a different colour in each corner, so a vertical or
    // horizontal flip or a rotation fails; and the bottom-right quadrant is
    // left to the background layer, so the fills must end where they should.
    // The camera sits on the equator and the prime meridian with north up, so
    // the quadrants of the globe are the quadrants of the view.
    const northWest = [0xE0, 0x80, 0x20]; // fill, top left
    const northEast = [0x20, 0xA0, 0x40]; // fill, top right
    const southWest = [0x20, 0x60, 0xC0]; // fill, bottom left
    const southEast = [0xC0, 0x20, 0x80]; // background, bottom right
    Map<String, Object> quadrant(String id, List<int> rgb) => {
      'id': id,
      'type': 'fill',
      'source': 'quadrants',
      'filter': [
        '==',
        ['get', 'id'],
        id,
      ],
      'paint': {
        'fill-color':
            '#${rgb.map((c) => c.toRadixString(16).padLeft(2, '0')).join()}',
        'fill-antialias': false,
      },
    };
    Map<String, Object> polygon(
      String id,
      double lng0,
      double lat0,
      double lng1,
      double lat1,
    ) => {
      'type': 'Feature',
      'properties': {'id': id},
      'geometry': {
        'type': 'Polygon',
        'coordinates': [
          [
            [lng0, lat0],
            [lng1, lat0],
            [lng1, lat1],
            [lng0, lat1],
            [lng0, lat0],
          ],
        ],
      },
    };
    final controller = await pumpMap(
      tester,
      // Not square, so a swapped width and height would show.
      size: const Size(300, 200),
      styleString: jsonEncode({
        'version': 8,
        'sources': {
          'quadrants': {
            'type': 'geojson',
            'data': {
              'type': 'FeatureCollection',
              'features': [
                polygon('nw', -180, 0, 0, 85),
                polygon('ne', 0, 0, 180, 85),
                polygon('sw', -180, -85, 0, 0),
              ],
            },
          },
        },
        'layers': [
          {
            'id': 'bg',
            'type': 'background',
            'paint': {'background-color': '#c02080'},
          },
          quadrant('nw', northWest),
          quadrant('ne', northEast),
          quadrant('sw', southWest),
        ],
      }),
    );
    await pumpFor(tester, const Duration(milliseconds: 500));
    final ratio = tester.view.devicePixelRatio;

    final pixels = await pumpUntil(
      tester,
      controller.readViewPixels(),
      'readViewPixels',
    );
    expect(pixels.width, closeTo(300 * ratio, ratio), reason: '$pixels');
    expect(pixels.height, closeTo(200 * ratio, ratio), reason: '$pixels');
    expect(pixels.pixels.length, pixels.width * pixels.height * 4);

    // The pixel at a fraction of the width and height, as [r, g, b, a].
    List<int> at(double x, double y) {
      final index =
          (pixels.height * y).floor() * pixels.width +
          (pixels.width * x).floor();
      return pixels.pixels.sublist(index * 4, index * 4 + 4);
    }

    void expectColour(List<int> rgba, List<int> rgb, String where) {
      for (var channel = 0; channel < 3; channel++) {
        expect(
          rgba[channel],
          closeTo(rgb[channel], 8),
          reason: '$where: rgba $rgba, want $rgb',
        );
      }
      expect(rgba[3], 255, reason: '$where: rgba $rgba');
    }

    expectColour(at(0.25, 0.25), northWest, 'top left');
    expectColour(at(0.75, 0.25), northEast, 'top right');
    expectColour(at(0.25, 0.75), southWest, 'bottom left');
    expectColour(at(0.75, 0.75), southEast, 'bottom right');
  });

  testWidgets('takeSnapshot sizes are logical pixels at the screen density', (
    tester,
  ) async {
    // The 300 x 300 map box of pumpMap.
    final controller = await pumpMap(tester);
    await pumpFor(tester, const Duration(milliseconds: 500));
    final ratio = tester.view.devicePixelRatio;

    final view = _pngSize(
      await pumpUntil(tester, controller.takeSnapshot(), 'takeSnapshot'),
    );
    expect(view.width, closeTo(300 * ratio, ratio), reason: '$view');
    expect(view.height, closeTo(300 * ratio, ratio), reason: '$view');

    final sized = _pngSize(
      await pumpUntil(
        tester,
        controller.takeSnapshot(width: 200, height: 100),
        'takeSnapshot 200 x 100',
      ),
    );
    expect(sized.width, closeTo(200 * ratio, ratio), reason: '$sized');
    expect(sized.height, closeTo(100 * ratio, ratio), reason: '$sized');
  });

  testWidgets('setMaximumFps, pauseMap and resumeMap keep the map usable', (
    tester,
  ) async {
    final controller = await pumpMap(tester);

    await pumpUntil(tester, controller.setMaximumFps(30), 'setMaximumFps');

    // Pausing stops rendering only: style calls still answer while paused.
    await pumpUntil(tester, controller.pauseMap(), 'pauseMap');
    await pumpFor(tester, const Duration(milliseconds: 300));
    expect(
      await pumpUntil(tester, controller.getLayerIds(), 'getLayerIds paused'),
      contains(backgroundLayerId),
    );
    await pumpUntil(tester, controller.resumeMap(), 'resumeMap');

    // Resuming twice is harmless, as is a second fps change after resume.
    await pumpUntil(tester, controller.resumeMap(), 'resumeMap again');
    await pumpUntil(tester, controller.setMaximumFps(60), 'setMaximumFps 60');

    await pumpUntil(
      tester,
      controller.moveCamera(CameraUpdate.zoomTo(4)),
      'moveCamera after resume',
    );
  });

  testWidgets('telemetry reads back as disabled after disabling it', (
    tester,
  ) async {
    final controller = await pumpMap(tester);

    // Only false is written: on iOS the flag is persisted in UserDefaults and
    // would outlive the test.
    await pumpUntil(
      tester,
      controller.setTelemetryEnabled(false),
      'setTelemetryEnabled',
    );
    expect(
      await pumpUntil(
        tester,
        controller.getTelemetryEnabled(),
        'getTelemetryEnabled',
      ),
      isFalse,
    );
  });

  testWidgets('map language calls complete on a style without labels', (
    tester,
  ) async {
    final controller = await pumpMap(tester);

    // The offline style has no symbol layers, so there is nothing to rewrite;
    // the calls must still succeed rather than fail on the empty case.
    await pumpUntil(tester, controller.setMapLanguage('it'), 'setMapLanguage');
    await pumpUntil(
      tester,
      controller.matchMapLanguageWithDeviceDefault(),
      'matchMapLanguageWithDeviceDefault',
    );
    expect(
      await pumpUntil(tester, controller.getLayerIds(), 'getLayerIds'),
      contains(backgroundLayerId),
    );
  });

  testWidgets('wait helpers complete after a move and with no tiles to load', (
    tester,
  ) async {
    final controller = await pumpMap(tester);

    await pumpUntil(
      tester,
      controller.moveCamera(
        CameraUpdate.newCameraPosition(
          const CameraPosition(target: LatLng(10, 10), zoom: 4),
        ),
      ),
      'moveCamera',
    );
    await pumpUntil(
      tester,
      controller.waitUntilMapIsIdleAfterMovement(),
      'waitUntilMapIsIdleAfterMovement after the move',
    );
    // A map already idle fires no more idle events on web: the wait must not
    // hang on one.
    await pumpUntil(
      tester,
      controller.waitUntilMapIsIdleAfterMovement(),
      'waitUntilMapIsIdleAfterMovement on an idle map',
    );

    // The offline style has no tiled sources, so there is nothing to wait for.
    await pumpUntil(
      tester,
      controller.waitUntilMapTilesAreLoaded(),
      'waitUntilMapTilesAreLoaded',
    );
  });

  testWidgets('clearAmbientCache completes on native, is unsupported on web', (
    tester,
  ) async {
    // A map is pumped so the native plugin is attached on every platform.
    await pumpMap(tester);

    if (testPlatform == TestPlatform.web) {
      // There is no offline support on web (documented in global.dart), and
      // the web implementation says so.
      await _expectThrows<UnsupportedError>(
        tester,
        clearAmbientCache(),
        'clearAmbientCache',
      );
      return;
    }
    await pumpUntil(tester, clearAmbientCache(), 'clearAmbientCache');
  });

  testWidgets('setOffline works on Android and is unsupported elsewhere', (
    tester,
  ) async {
    await pumpMap(tester);

    if (testPlatform != TestPlatform.android) {
      // MapLibre iOS and maplibre-gl-js have no offline switch, so the call
      // is rejected in Dart before it reaches a channel with no handler.
      expect(() => setOffline(true), throwsUnsupportedError);
      return;
    }
    await pumpUntil(tester, setOffline(true), 'setOffline true');
    // Hand the network state back to the system for the tests that follow.
    await pumpUntil(tester, setOffline(false), 'setOffline false');
  });

  testWidgets(
    'rebuilding the widget with a new styleString reloads the style',
    (tester) async {
      final loads = _StyleLoads();
      final created = Completer<MapLibreMapController>();

      MapLibreMap buildMap({
        required String style,
        required bool gestures,
      }) => MapLibreMap(
        styleString: style,
        initialCameraPosition: const CameraPosition(
          target: LatLng(0, 0),
          zoom: 3,
        ),
        rotateGesturesEnabled: gestures,
        tiltGesturesEnabled: gestures,
        zoomGesturesEnabled: gestures,
        compassEnabled: gestures,
        onMapCreated: (controller) {
          if (!created.isCompleted) created.complete(controller);
        },
        onStyleLoadedCallback: loads.onLoaded,
      );

      final firstLoad = loads.next;
      await tester.pumpWidget(
        _mapApp(buildMap(style: offlineStyle, gestures: true)),
      );
      final controller = await pumpUntil(
        tester,
        created.future,
        'onMapCreated',
      );
      await pumpUntil(tester, firstLoad, 'onStyleLoaded');

      // Same tree shape, so the map state is kept and only its options change.
      final secondLoad = loads.next;
      await tester.pumpWidget(
        _mapApp(buildMap(style: _secondStyle, gestures: false)),
      );
      await pumpUntil(tester, secondLoad, 'onStyleLoaded after rebuild');
      expect(loads.count, 2);

      final layerIds = await pumpUntil(
        tester,
        controller.getLayerIds(),
        'getLayerIds',
      );
      expect(layerIds, contains(_secondBackgroundId));
      expect(layerIds, isNot(contains(backgroundLayerId)));

      // Flipping the gesture flags back must not disturb the loaded style.
      await tester.pumpWidget(
        _mapApp(buildMap(style: _secondStyle, gestures: true)),
      );
      await pumpFor(tester, const Duration(milliseconds: 500));
      expect(loads.count, 2);
    },
  );
}

/// Counts style loads and hands out a future for the next one.
class _StyleLoads {
  int count = 0;
  Completer<void> _next = Completer<void>();

  /// Completes on the next style load after this getter is read.
  Future<void> get next => _next.future;

  void onLoaded() {
    count++;
    final current = _next;
    _next = Completer<void>();
    current.complete();
  }
}

/// The same tree [pumpMap] builds, so pumping it again updates the map in
/// place instead of creating a new one.
Widget _mapApp(MapLibreMap map) => MaterialApp(
  home: Scaffold(
    body: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(width: 400, height: 400, child: map),
    ),
  ),
);

/// Reads the style through getStyle and decodes it.
Future<Map<String, dynamic>> _readStyle(
  WidgetTester tester,
  MapLibreMapController controller,
) async {
  final json = await pumpUntil(tester, controller.getStyle(), 'getStyle');
  expect(json, isNotNull, reason: 'getStyle returned null');
  return (jsonDecode(json!) as Map).cast<String, dynamic>();
}

List<Object?> _layerIdsOf(Map<String, dynamic> style) => [
  for (final layer in style['layers'] as List) (layer as Map)['id'],
];

Future<Uint8List> _loadPng(WidgetTester tester, String asset) async {
  final data = await pumpUntil(tester, rootBundle.load(asset), 'load $asset');
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

/// Expects [future] to fail with an [E]. Other errors propagate, so a wrong
/// error type fails the test with the real cause.
Future<void> _expectThrows<E extends Object>(
  WidgetTester tester,
  Future<Object?> future,
  String label,
) async {
  try {
    await pumpUntil(tester, future, label);
  } on E {
    return;
  }
  fail('$label: expected $E, the call succeeded');
}

/// Width and height of a PNG in pixels, read from its IHDR chunk.
Size _pngSize(Uint8List png) {
  final data = ByteData.sublistView(png);
  return Size(data.getUint32(16).toDouble(), data.getUint32(20).toDouble());
}
