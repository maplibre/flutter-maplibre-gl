// Integration test: a GeoJSON change completes when its source, its style or
// its map goes away while the data is still loading.
//
// On web, maplibre-gl-js stops listening to its workers when it drops a style,
// so the promise of a change they still work on never settles. Only a live map
// with real workers shows this. The data is large, so each change is still
// pending when the source goes away.
//
// Run on a device or simulator (Android, iOS):
//   flutter test integration_test/geojson_pending_change_test.dart \
//     -d <device id>
//
// Run on Chrome (with chromedriver listening on :4444):
//   flutter drive --driver=test_driver/integration_test.dart \
//     --target=integration_test/geojson_pending_change_test.dart -d chrome
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:material_ui/material_ui.dart';

import 'support/map_harness.dart';

const _sourceId = 'pending-points';

/// Far more than the data needs to load.
const _wait = Duration(seconds: 15);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final data = pointCollection(count: 20000);
  final feature = (data['features'] as List).first as Map<String, dynamic>;

  final changes = <String, Future<void> Function(MapLibreMapController)>{
    'setGeoJsonSource': (controller) =>
        controller.setGeoJsonSource(_sourceId, data),
    'setGeoJsonFeature': (controller) =>
        controller.setGeoJsonFeature(_sourceId, feature),
    'editGeoJsonSource': (controller) =>
        controller.editGeoJsonSource(_sourceId, jsonEncode(data)),
    // A data url needs no network, but only a browser loads it.
    if (testPlatform == TestPlatform.web)
      'editGeoJsonUrl': (controller) => controller.editGeoJsonUrl(
        _sourceId,
        Uri.dataFromString(
          jsonEncode(data),
          mimeType: 'application/json',
        ).toString(),
      ),
  };

  for (final MapEntry(key: name, value: change) in changes.entries) {
    testWidgets('$name completes when setStyle replaces the style', (
      tester,
    ) async {
      final controller = await _pumpMapWithSource(tester, data);
      final pending = change(controller);
      // Lets the change reach the platform before setStyle.
      await Future<void>.delayed(Duration.zero);
      await pumpUntil(tester, controller.setStyle(offlineStyle), 'setStyle');
      await pumpUntil(tester, pending, name, timeout: _wait);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('setGeoJsonSource completes when the source is removed', (
    tester,
  ) async {
    final controller = await _pumpMapWithSource(tester, data);
    final pending = controller.setGeoJsonSource(_sourceId, data);
    await Future<void>.delayed(Duration.zero);
    await pumpUntil(tester, controller.removeSource(_sourceId), 'removeSource');
    await pumpUntil(tester, pending, 'setGeoJsonSource', timeout: _wait);
    expect(tester.takeException(), isNull);
  });

  testWidgets('setGeoJsonSource completes when the map is disposed', (
    tester,
  ) async {
    final controller = await _pumpMapWithSource(tester, data);
    final pending = controller.setGeoJsonSource(_sourceId, data);
    await Future<void>.delayed(Duration.zero);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await pumpUntil(tester, pending, 'setGeoJsonSource', timeout: _wait);
    expect(tester.takeException(), isNull);
  });
}

/// A map whose GeoJSON source [_sourceId] holds [data].
Future<MapLibreMapController> _pumpMapWithSource(
  WidgetTester tester,
  Map<String, dynamic> data,
) async {
  final controller = await pumpMap(tester);
  await pumpUntil(
    tester,
    controller.addGeoJsonSource(_sourceId, data),
    'addGeoJsonSource',
  );
  return controller;
}
