// Regression test for a map in a TextureView showing its last change only when
// another frame follows. See TextureViewRedraw.java.
//
// The map draws one frame after each image, then stays still. The color is read
// from the picture Flutter composes, which includes the map in this mode.
//
//   flutter test integration_test/android_texture_view_test.dart -d <device>
import 'dart:typed_data' show Uint8List;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:material_ui/material_ui.dart';

import 'support/map_harness.dart';

const _imageId = 'square';
const _red = Color(0xFFFF0000);
const _green = Color(0xFF00FF00);
const _blue = Color(0xFF0000FF);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a TextureView map shows a change that draws a single frame',
    (tester) async {
      final controller = await pumpMap(
        tester,
        builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
          styleString: offlineStyle,
          androidView: const AndroidMapView(
            surface: AndroidMapSurface.textureView,
          ),
          initialCameraPosition: const CameraPosition(
            target: LatLng(0, 1),
            zoom: 3,
          ),
          onMapCreated: onMapCreated,
          onStyleLoadedCallback: onStyleLoaded,
        ),
      );

      Future<void> setImage(Color color) async {
        final png = await pumpUntil(tester, _squarePng(color), 'PNG');
        await pumpUntil(
          tester,
          controller.addImage(_imageId, png),
          'addImage $color',
        );
      }

      Future<void> expectShown(Color color) => pumpUntilValue<Color>(
        tester,
        () => _colorAtMapCenter(tester),
        (shown) => shown == color,
        '$color at the map center',
      );

      await setImage(_red);
      await pumpUntil(
        tester,
        controller.addGeoJsonSource('point', pointCollection(count: 1)),
        'addGeoJsonSource',
      );
      await pumpUntil(
        tester,
        controller.addSymbolLayer(
          'point',
          'symbol',
          const SymbolLayerProperties(
            iconImage: _imageId,
            iconAllowOverlap: true,
          ),
        ),
        'addSymbolLayer',
      );
      await expectShown(_red);
      // Let the symbol fade end, so nothing else draws the map.
      await pumpFor(tester, const Duration(seconds: 2));

      for (final color in [_green, _blue, _red]) {
        await setImage(color);
        await expectShown(color);
      }
    },
    skip: testPlatform != TestPlatform.android,
  );
}

/// The color Flutter composes at the center of the map.
Future<Color> _colorAtMapCenter(WidgetTester tester) async {
  final map = find.byType(MapLibreMap);
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.ancestor(of: map, matching: find.byType(RepaintBoundary)).first,
  );
  final center = boundary.globalToLocal(tester.getCenter(map));
  final image = await boundary.toImage();
  try {
    final bytes = (await image.toByteData())!;
    final offset = (center.dy.floor() * image.width + center.dx.floor()) * 4;
    return Color.fromARGB(
      bytes.getUint8(offset + 3),
      bytes.getUint8(offset),
      bytes.getUint8(offset + 1),
      bytes.getUint8(offset + 2),
    );
  } finally {
    image.dispose();
  }
}

/// A 64 x 64 PNG of one opaque [color].
Future<Uint8List> _squarePng(Color color) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    const Rect.fromLTWH(0, 0, 64, 64),
    Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(64, 64);
  picture.dispose();
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return bytes!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}
