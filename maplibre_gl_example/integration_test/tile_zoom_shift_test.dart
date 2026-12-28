// Integration test for MapLibreMap.tileZoomShift.
//
// The option sets the tile zoom shift of MapLibre Native on Android and iOS,
// which a unit test with a mocked channel never reaches. Which tiles a map
// loads cannot be read from a test, but a filter with `["zoom"]` sees the zoom
// of the tile it runs in. So these tests keep the map at zoom 4 and draw one
// circle for each tile zoom a shift can lead to, each only in the tiles of
// its zoom: the circle that shows names the zoom of the loaded tiles. Three
// more circles check the zoom range of a layer, which holds for the camera and
// for the tiles: the one with a minzoom of 6 never shows, the one with a
// minzoom of 4 hides in lower tiles, and the one with a maxzoom of 5 hides in
// higher tiles. Web ignores the option, so there the map always loads the
// tiles of zoom 4.
import 'dart:math' show Point;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:material_ui/material_ui.dart';

import 'support/map_harness.dart';

const _sourceId = 'shift-points';
const _minzoom6LayerId = 'shift-minzoom-6';
const _minzoom4LayerId = 'shift-minzoom-4';
const _maxzoom5LayerId = 'shift-maxzoom-5';
const _point = LatLng(0, 1);
const _cameraZoom = 4;
final _camera = CameraPosition(target: _point, zoom: _cameraZoom.toDouble());

/// The tile zooms that the shifts of these tests lead to, from zoom 4.
const _tileZooms = [2, 4, 5, 6];

String _tileZoomLayerId(int zoom) => 'shift-tile-zoom-$zoom';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('tileZoomShift', () {
    testWidgets('without it, the map loads the tiles of its own zoom', (
      tester,
    ) async {
      final controller = await pumpMap(tester, initialCameraPosition: _camera);
      await _addCircles(tester, controller);

      await _waitForTileZoom(tester, controller, _cameraZoom);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a map created with 2 loads tiles two zoom levels higher', (
      tester,
    ) async {
      final controller = await pumpMap(
        tester,
        builder: (onMapCreated, onStyleLoaded) =>
            _map(onMapCreated, onStyleLoaded, shift: 2),
      );
      await _addCircles(tester, controller);

      await _waitForTileZoom(tester, controller, _shiftedZoom(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a change is applied as an update', (tester) async {
      late MapCreatedCallback created;
      late OnStyleLoadedCallback styleLoaded;
      final controller = await pumpMap(
        tester,
        builder: (onMapCreated, onStyleLoaded) {
          created = onMapCreated;
          styleLoaded = onStyleLoaded;
          return _map(onMapCreated, onStyleLoaded, shift: 0);
        },
      );
      await _addCircles(tester, controller);
      await _waitForTileZoom(tester, controller, _cameraZoom);

      for (final shift in [2, 0, 1, -2]) {
        await _update(
          tester,
          controller,
          _map(created, styleLoaded, shift: shift.toDouble()),
          'tileZoomShift: $shift',
        );
        await _waitForTileZoom(tester, controller, _shiftedZoom(shift));
      }
    });
  });
}

/// The zoom of the tiles that a map at zoom 4 loads with [shift].
int _shiftedZoom(int shift) => kIsWeb ? _cameraZoom : _cameraZoom + shift;

MapLibreMap _map(
  MapCreatedCallback onMapCreated,
  OnStyleLoadedCallback onStyleLoaded, {
  required double shift,
}) => MapLibreMap(
  styleString: offlineStyle,
  initialCameraPosition: _camera,
  tileZoomShift: shift,
  onMapCreated: onMapCreated,
  onStyleLoadedCallback: onStyleLoaded,
);

/// Adds a GeoJSON source with one point and the circle layers that draw it:
/// one for each of [_tileZooms], only in the tiles of that zoom, and three with
/// a zoom range of their own.
Future<void> _addCircles(
  WidgetTester tester,
  MapLibreMapController controller,
) async {
  await pumpUntil(
    tester,
    controller.addGeoJsonSource(_sourceId, pointCollection(count: 1)),
    'addGeoJsonSource',
  );
  for (final zoom in _tileZooms) {
    await pumpUntil(
      tester,
      controller.addCircleLayer(
        _sourceId,
        _tileZoomLayerId(zoom),
        const CircleLayerProperties(circleRadius: 10),
        filter: [
          '==',
          ['zoom'],
          zoom,
        ],
      ),
      'addCircleLayer for the tiles of zoom $zoom',
    );
  }
  for (final (layerId, minzoom, maxzoom) in [
    (_minzoom6LayerId, 6.0, null),
    (_minzoom4LayerId, 4.0, null),
    (_maxzoom5LayerId, null, 5.0),
  ]) {
    await pumpUntil(
      tester,
      controller.addCircleLayer(
        _sourceId,
        layerId,
        const CircleLayerProperties(circleRadius: 10),
        minzoom: minzoom,
        maxzoom: maxzoom,
      ),
      'addCircleLayer $layerId',
    );
  }
}

/// Waits until the map draws the circle of the tiles of zoom [expected] and
/// none of the other tile zooms. The layers with a zoom range must show only
/// when both the camera and the tiles are inside it.
Future<void> _waitForTileZoom(
  WidgetTester tester,
  MapLibreMapController controller,
  int expected,
) async {
  final screen = await pumpUntil(
    tester,
    controller.toScreenLocation(_point),
    'toScreenLocation',
  );
  final point = Point<double>(screen.x.toDouble(), screen.y.toDouble());
  Future<bool> drawn(String layerId) async {
    final features = await controller.queryRenderedFeatures(point, [
      layerId,
    ], null);
    return features.isNotEmpty;
  }

  await pumpUntilValue(
    tester,
    () async => [
      for (final zoom in _tileZooms)
        if (await drawn(_tileZoomLayerId(zoom))) zoom,
    ],
    (drawnZooms) => drawnZooms.length == 1 && drawnZooms.single == expected,
    'tiles of zoom $expected loaded',
  );
  for (final (layerId, shows) in [
    (_minzoom6LayerId, false),
    (_minzoom4LayerId, expected >= 4),
    (_maxzoom5LayerId, expected < 5),
  ]) {
    final isDrawn = await pumpUntil(
      tester,
      drawn(layerId),
      'queryRenderedFeatures',
    );
    expect(isDrawn, shows, reason: '$layerId, tiles of zoom $expected');
  }
}

/// Rebuilds the map with [map], in the same tree [pumpMap] built, and waits
/// for the option update to come back from the platform: the controller
/// notifies its listeners once the platform has answered.
Future<void> _update(
  WidgetTester tester,
  MapLibreMapController controller,
  MapLibreMap map,
  String label,
) async {
  var notified = false;
  void listener() => notified = true;
  controller.addListener(listener);
  try {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 300, height: 300, child: map),
          ),
        ),
      ),
    );
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (!notified) {
      if (DateTime.now().isAfter(deadline)) {
        fail('Timed out waiting for the $label update');
      }
      await tester.pump(const Duration(milliseconds: 50));
    }
  } finally {
    controller.removeListener(listener);
  }
  expect(tester.takeException(), isNull, reason: label);
}
