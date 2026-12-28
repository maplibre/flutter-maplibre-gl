// Temporary: finds why android_texture_view_test.dart fails on the CI emulator.
// ignore_for_file: avoid_print
import 'dart:math' show Point, max, min;
import 'dart:typed_data' show Uint8List;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:material_ui/material_ui.dart';

import 'support/map_harness.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  for (final (name, view, transitions) in [
    ('surface', const AndroidMapView(), true),
    (
      'texture',
      const AndroidMapView(surface: AndroidMapSurface.textureView),
      true,
    ),
    (
      'textureNoFade',
      const AndroidMapView(surface: AndroidMapSurface.textureView),
      false,
    ),
  ]) {
    testWidgets('DIAG $name', (tester) async {
      final c = await pumpMap(
        tester,
        builder: (a, b) => MapLibreMap(
          styleString: offlineStyle,
          androidView: view,
          symbolPlacementTransitionsEnabled: transitions,
          initialCameraPosition: const CameraPosition(
            target: LatLng(0, 1),
            zoom: 3,
          ),
          onMapCreated: a,
          onStyleLoadedCallback: b,
        ),
      );
      Future<void> log(String step) async {
        for (var i = 0; i < 3; i++) {
          await pumpFor(tester, const Duration(milliseconds: 700));
          final p = await c.toScreenLocation(const LatLng(0, 1));
          final q = await c.queryRenderedFeatures(
            Point(p.x.toDouble(), p.y.toDouble()),
            ['symbol'],
            null,
          );
          print(
            'DIAG $name $step#$i dpr=${tester.view.devicePixelRatio} '
            'at=$p features=${q.length} ${await _scan(tester)}',
          );
        }
      }

      await log('empty');
      await c.addImage('square', await _png(const Color(0xFFFF0000)));
      await c.addGeoJsonSource('point', pointCollection(count: 1));
      await c.addSymbolLayer(
        'point',
        'symbol',
        const SymbolLayerProperties(
          iconImage: 'square',
          iconAllowOverlap: true,
        ),
      );
      await log('red');
      await c.setLayerProperties(
        backgroundLayerId,
        const BackgroundLayerProperties(backgroundColor: '#00ffff'),
      );
      await log('cyanBackground');
      await c.moveCamera(CameraUpdate.newLatLng(const LatLng(0, 1.0001)));
      await log('moved');
      await c.addImage('square', await _png(const Color(0xFF00FF00)));
      await log('green');
    });
  }
}

/// The distinct colors in the map's box and the bounds of each.
Future<String> _scan(WidgetTester tester) async {
  final map = find.byType(MapLibreMap);
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.ancestor(of: map, matching: find.byType(RepaintBoundary)).first,
  );
  final rect = tester.getRect(map);
  final image = await boundary.toImage();
  final bytes = (await image.toByteData())!;
  final found = <int, List<int>>{};
  for (var y = rect.top.toInt(); y < rect.bottom.toInt(); y += 2) {
    for (var x = rect.left.toInt(); x < rect.right.toInt(); x += 2) {
      final rgba = bytes.getUint32((y * image.width + x) * 4);
      final b = found.putIfAbsent(rgba, () => [0, x, y, x, y]);
      b[0]++;
      b[1] = min(b[1], x);
      b[2] = min(b[2], y);
      b[3] = max(b[3], x);
      b[4] = max(b[4], y);
    }
  }
  image.dispose();
  final top = found.entries.toList()
    ..sort((a, b) => b.value[0].compareTo(a.value[0]));
  return [
    'map=$rect',
    for (final e in top.take(4)) '${e.key.toRadixString(16)}:${e.value}',
  ].join(' ');
}

Future<Uint8List> _png(Color color) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    const Rect.fromLTWH(0, 0, 64, 64),
    Paint()..color = color,
  );
  final image = await recorder.endRecording().toImage(64, 64);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}
