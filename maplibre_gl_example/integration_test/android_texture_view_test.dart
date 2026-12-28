// Regression test for a map in a TextureView showing its last change only when
// another frame follows. See TextureViewRedraw.java.
//
// The map draws one frame for each new background color, then stays still. The
// color is read from the picture Flutter composes, which includes the map in
// this mode. The test uses no icon: the emulator on CI does not draw them.
//
//   flutter test integration_test/android_texture_view_test.dart -d <device>
import 'dart:convert' show jsonDecode, jsonEncode;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:material_ui/material_ui.dart';

import 'support/map_harness.dart';

/// Without transitions a new color is one frame, not a fade.
final String _style = jsonEncode({
  ...jsonDecode(offlineStyle) as Map<String, dynamic>,
  'transition': {'duration': 0, 'delay': 0},
});

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a TextureView map shows a change that draws a single frame',
    (tester) async {
      final controller = await pumpMap(
        tester,
        builder: (onMapCreated, onStyleLoaded) => MapLibreMap(
          styleString: _style,
          androidView: const AndroidMapView(
            surface: AndroidMapSurface.textureView,
          ),
          onMapCreated: onMapCreated,
          onStyleLoadedCallback: onStyleLoaded,
        ),
      );
      // Let the first frames end, so nothing else draws the map.
      await pumpFor(tester, const Duration(seconds: 2));

      for (final (hex, color) in const [
        ('#ff0000', Color(0xFFFF0000)),
        ('#00ff00', Color(0xFF00FF00)),
        ('#0000ff', Color(0xFF0000FF)),
      ]) {
        await pumpUntil(
          tester,
          controller.setLayerProperties(
            backgroundLayerId,
            BackgroundLayerProperties(backgroundColor: hex),
          ),
          'background $hex',
        );
        await pumpUntilValue<Color>(
          tester,
          () => _colorAtMapCenter(tester),
          (shown) => shown == color,
          '$hex at the map center',
        );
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
