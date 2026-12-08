// Integration test for MapLibreMap.tileZoomShift.
//
// The option sets the tile zoom shift of MapLibre Native on Android and iOS,
// which a unit test with a mocked channel never reaches. Which tiles a map
// loads cannot be read from a test, but a filter with `["zoom"]` sees the zoom
// of the tile it runs in. So these tests keep the map at zoom 4 and draw one
// circle only in tiles of zoom 6 and higher: it shows only while the map
// loads tiles two zoom levels above its own. A second circle without a filter
// tells when the tiles have loaded. A third circle, in a layer with a minzoom
// of 6, never shows: the zoom range of a layer follows the camera, whatever
// the tiles. Web ignores the option, so there the filtered circle stays hidden.
import 'dart:math' show Point;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:material_ui/material_ui.dart';

import 'support/map_harness.dart';

const _sourceId = 'shift-points';
const _anyTileLayerId = 'shift-any-tile';
const _zoom6TileLayerId = 'shift-zoom-6-tile';
const _minzoom6LayerId = 'shift-minzoom-6';
const _point = LatLng(0, 1);
const _camera = CameraPosition(target: _point, zoom: 4);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('tileZoomShift', () {
    testWidgets('without it, the map loads the tiles of its own zoom', (
      tester,
    ) async {
      final controller = await pumpMap(tester, initialCameraPosition: _camera);
      await _addCircles(tester, controller);

      await _waitForZoom6Tiles(tester, controller, loaded: false);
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

      await _waitForZoom6Tiles(tester, controller, loaded: !kIsWeb);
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
      await _waitForZoom6Tiles(tester, controller, loaded: false);

      for (final shift in [2.0, 0.0, 1.0, 2.0]) {
        await _update(
          tester,
          controller,
          _map(created, styleLoaded, shift: shift),
          'tileZoomShift: $shift',
        );
        await _waitForZoom6Tiles(
          tester,
          controller,
          loaded: shift == 2 && !kIsWeb,
        );
      }
    });
  });
}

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

/// Adds a GeoJSON source with one point and three circle layers that draw it:
/// one in every tile, one only in tiles of zoom 6 and higher, and one only
/// while the camera is at zoom 6 or higher.
Future<void> _addCircles(
  WidgetTester tester,
  MapLibreMapController controller,
) async {
  await pumpUntil(
    tester,
    controller.addGeoJsonSource(_sourceId, pointCollection(count: 1)),
    'addGeoJsonSource',
  );
  await pumpUntil(
    tester,
    controller.addCircleLayer(
      _sourceId,
      _anyTileLayerId,
      const CircleLayerProperties(circleRadius: 10),
    ),
    'addCircleLayer for every tile',
  );
  await pumpUntil(
    tester,
    controller.addCircleLayer(
      _sourceId,
      _zoom6TileLayerId,
      const CircleLayerProperties(circleRadius: 10),
      filter: [
        '>=',
        ['zoom'],
        6,
      ],
    ),
    'addCircleLayer for tiles of zoom 6 and higher',
  );
  await pumpUntil(
    tester,
    controller.addCircleLayer(
      _sourceId,
      _minzoom6LayerId,
      const CircleLayerProperties(circleRadius: 10),
      minzoom: 6,
    ),
    'addCircleLayer with a minzoom of 6',
  );
}

/// Waits until the circle of every tile is drawn and the circle of the tiles
/// of zoom 6 and higher is drawn too, or is not, as [loaded] says. The circle
/// of the layer with a minzoom of 6 must stay hidden.
Future<void> _waitForZoom6Tiles(
  WidgetTester tester,
  MapLibreMapController controller, {
  required bool loaded,
}) async {
  final screen = await pumpUntil(
    tester,
    controller.toScreenLocation(_point),
    'toScreenLocation',
  );
  final point = Point<double>(screen.x.toDouble(), screen.y.toDouble());
  final circles = await pumpUntilValue(
    tester,
    () async {
      final inAnyTile = await controller.queryRenderedFeatures(point, [
        _anyTileLayerId,
      ], null);
      final inZoom6Tile = await controller.queryRenderedFeatures(point, [
        _zoom6TileLayerId,
      ], null);
      final inMinzoom6Layer = await controller.queryRenderedFeatures(point, [
        _minzoom6LayerId,
      ], null);
      return (
        drawn: inAnyTile.isNotEmpty,
        zoom6: inZoom6Tile.isNotEmpty,
        minzoom6: inMinzoom6Layer.isNotEmpty,
      );
    },
    (circles) => circles.drawn && circles.zoom6 == loaded,
    'tiles of zoom 6 ${loaded ? 'loaded' : 'not loaded'}',
  );
  expect(circles.minzoom6, isFalse, reason: 'the camera is at zoom 4');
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
