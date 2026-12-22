// Integration tests for what the map's HTTP requests carry and when they go
// out.
//
// Covered: setHttpHeaders adding headers to every request until they are
// cleared, a User-Agent among them replacing the default one,
// setCustomHeaders adding its headers only where its filter matches, and
// forceOnlineMode taking the network back after setOffline(true).
//
// The tiles come from a server inside the test process, which needs dart:io:
// on web, where both calls are unsupported, the tests check that instead.
//
// Run on Android or iOS:
//   flutter test integration_test/http_requests_test.dart -d <device id>
// Run on web (chromedriver on :4444):
//   flutter drive --driver=test_driver/integration_test.dart \
//     --target=integration_test/http_requests_test.dart -d chrome
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'support/map_harness.dart';
import 'support/tile_server.dart'
    if (dart.library.io) 'support/tile_server_io.dart';

const _header = 'x-integration-test';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('setHttpHeaders adds the headers to each request until they '
      'are cleared', (tester) async {
    final controller = await pumpMap(tester);
    if (kIsWeb) {
      // The browser sends the requests of maplibre-gl-js itself.
      await expectFails(
        tester,
        setHttpHeaders({_header: 'one'}),
        'setHttpHeaders',
        isUnsupportedError,
      );
      return;
    }
    addTearDown(() => setHttpHeaders({}));
    final server = await TileServer.start(tileBytes: 256);
    addTearDown(server.close);

    await pumpUntil(
      tester,
      setHttpHeaders({_header: 'one'}),
      'setHttpHeaders',
    );
    await _showTiles(tester, controller, server);
    await pumpUntilTrue(
      tester,
      () => server.tileRequests > 0,
      'tile requests',
      timeout: const Duration(seconds: 20),
    );
    for (final headers in server.tileHeaders) {
      expect(headers[_header], 'one', reason: '$headers');
    }

    await pumpUntil(tester, setHttpHeaders({}), 'setHttpHeaders cleared');
    server.tileHeaders.clear();
    // Tiles the map has not asked for yet.
    await pumpUntil(
      tester,
      controller.moveCamera(CameraUpdate.zoomTo(5)),
      'moveCamera',
    );
    await pumpUntilTrue(
      tester,
      () => server.tileHeaders.isNotEmpty,
      'tile requests after clearing the headers',
      timeout: const Duration(seconds: 20),
    );
    for (final headers in server.tileHeaders) {
      expect(headers, isNot(contains(_header)), reason: '$headers');
    }
  });

  testWidgets('setHttpHeaders with a User-Agent sends it with the other '
      'headers', (tester) async {
    final controller = await pumpMap(tester);
    if (kIsWeb) return;
    addTearDown(() => setHttpHeaders({}));
    final server = await TileServer.start(tileBytes: 256);
    addTearDown(server.close);

    await pumpUntil(
      tester,
      setHttpHeaders({_header: 'two', 'User-Agent': 'integration-test'}),
      'setHttpHeaders',
    );
    await _showTiles(tester, controller, server);
    await pumpUntilTrue(
      tester,
      () => server.tileRequests > 0,
      'tile requests',
      timeout: const Duration(seconds: 20),
    );
    for (final headers in server.tileHeaders) {
      expect(headers[_header], 'two', reason: '$headers');
      expect(headers['user-agent'], 'integration-test', reason: '$headers');
    }
  });

  testWidgets('setCustomHeaders adds its headers only to the requests its '
      'filter matches', (tester) async {
    final controller = await pumpMap(tester);
    if (kIsWeb) {
      await expectFails(
        tester,
        controller.setCustomHeaders({_header: 'custom'}, []),
        'setCustomHeaders',
        isUnsupportedError,
      );
      return;
    }
    final server = await TileServer.start(tileBytes: 256);
    addTearDown(server.close);

    try {
      await pumpUntil(
        tester,
        controller.setCustomHeaders({_header: 'custom'}, ['/no-such-path/']),
        'setCustomHeaders with a filter that matches nothing',
      );
      await _showTiles(tester, controller, server);
      await pumpUntilTrue(
        tester,
        () => server.tileRequests > 0,
        'tile requests',
        timeout: const Duration(seconds: 20),
      );
      for (final headers in server.tileHeaders) {
        expect(headers, isNot(contains(_header)), reason: '$headers');
      }

      await pumpUntil(
        tester,
        controller.setCustomHeaders({_header: 'custom'}, ['/tiles/']),
        'setCustomHeaders with a filter that matches the tiles',
      );
      expect(
        await pumpUntil(
          tester,
          controller.getCustomHeaders(),
          'getCustomHeaders',
        ),
        {_header: 'custom'},
      );
      server.tileHeaders.clear();
      // Tiles the map has not asked for yet.
      await pumpUntil(
        tester,
        controller.moveCamera(CameraUpdate.zoomTo(5)),
        'moveCamera',
      );
      await pumpUntilTrue(
        tester,
        () => server.tileHeaders.isNotEmpty,
        'tile requests after the matching filter',
        timeout: const Duration(seconds: 20),
      );
      for (final headers in server.tileHeaders) {
        expect(headers[_header], 'custom', reason: '$headers');
      }
    } finally {
      await pumpUntil(
        tester,
        controller.setCustomHeaders({}, []),
        'setCustomHeaders cleared',
      );
    }
  });

  testWidgets('forceOnlineMode takes the network back after setOffline(true)', (
    tester,
  ) async {
    final controller = await pumpMap(tester);
    if (testPlatform != TestPlatform.android) {
      // MapLibre iOS and maplibre-gl-js have no offline switch.
      expect(() => setOffline(true), throwsUnsupportedError);
      return;
    }
    addTearDown(() => setOffline(false));
    final server = await TileServer.start(tileBytes: 256);
    addTearDown(server.close);

    await pumpUntil(tester, setOffline(true), 'setOffline true');
    await _showTiles(tester, controller, server);
    await pumpFor(tester, const Duration(seconds: 2));
    expect(server.tileRequests, 0, reason: 'no request while offline');

    await pumpUntil(tester, controller.forceOnlineMode(), 'forceOnlineMode');
    // Tiles the map has not asked for yet, in case the ones it gave up on
    // are not retried.
    await pumpUntil(
      tester,
      controller.moveCamera(CameraUpdate.zoomTo(5)),
      'moveCamera',
    );
    await pumpUntilTrue(
      tester,
      () => server.tileRequests > 0,
      'tile requests once online',
      timeout: const Duration(seconds: 20),
      quiet: Duration.zero,
    );
  });
}

/// Adds a raster layer of [server]'s tiles to the map.
Future<void> _showTiles(
  WidgetTester tester,
  MapLibreMapController controller,
  TileServer server,
) async {
  await pumpUntil(
    tester,
    controller.addSource(
      'tiles',
      RasterSourceProperties(tiles: [server.tileUrl], tileSize: 256),
    ),
    'addSource',
  );
  await pumpUntil(
    tester,
    controller.addRasterLayer('tiles', 'tiles', const RasterLayerProperties()),
    'addRasterLayer',
  );
}
