import 'dart:ui' show Color;

import 'package:flutter/painting.dart' show EdgeInsets;
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/ornaments/ornaments.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

/// Margins as `MapLibreMapOptions.toMap()` writes a `Point`: `[x, y]`.
List<dynamic> _point(num x, num y) => <dynamic>[x, y];

void main() {
  test('defaults are the Android SDK ones', () {
    final config = OrnamentConfig();
    expect(config.compassEnabled, isTrue);
    expect(
      config.compass,
      const OrnamentPlacement(OrnamentPosition.topRight, EdgeInsets.all(4)),
    );
    expect(config.logoEnabled, isTrue);
    expect(config.logo.position, OrnamentPosition.bottomLeft);
    expect(config.attributionEnabled, isTrue);
    expect(
      config.attribution,
      const OrnamentPlacement(
        OrnamentPosition.bottomLeft,
        EdgeInsets.fromLTRB(92, 4, 4, 4),
      ),
    );
    expect(config.attributionButtonColor, isNull);
    expect(config.scaleBarEnabled, isFalse);
    expect(config.scaleBar.position, OrnamentPosition.bottomLeft);
    expect(config.scaleBarUnit, ScaleBarUnit.metric);
  });

  test('reads the maplibre_gl option formats', () {
    final config = OrnamentConfig({
      'compassEnabled': false,
      'compassViewPosition': CompassViewPosition.bottomLeft.index,
      'compassViewMargins': _point(10, 20),
      'logoEnabled': false,
      'logoViewPosition': LogoViewPosition.topRight.index,
      'logoViewMargins': _point(1.5, 2.5),
      'attributionEnabled': false,
      'attributionButtonPosition': AttributionButtonPosition.topLeft.index,
      'attributionButtonMargins': _point(6, 7),
      'attributionButtonColor': const Color(0x80FF0000).toARGB32(),
      'scaleControlEnabled': true,
      'scaleControlPosition': ScaleControlPosition.topRight.index,
      'scaleControlUnit': ScaleControlUnit.nautical.index,
    });

    expect(config.compassEnabled, isFalse);
    expect(config.compass.position, OrnamentPosition.bottomLeft);
    expect(config.compass.horizontalMargin, 10);
    expect(config.compass.verticalMargin, 20);
    expect(config.logoEnabled, isFalse);
    expect(config.logo.position, OrnamentPosition.topRight);
    expect(config.logo.margins, const EdgeInsets.fromLTRB(0, 2.5, 1.5, 0));
    expect(config.attributionEnabled, isFalse);
    expect(config.attribution.position, OrnamentPosition.topLeft);
    expect(config.attribution.margins, const EdgeInsets.fromLTRB(6, 7, 0, 0));
    expect(config.attributionButtonColor, const Color(0x80FF0000));
    expect(config.scaleBarEnabled, isTrue);
    expect(config.scaleBar.position, OrnamentPosition.topRight);
    expect(config.scaleBarUnit, ScaleBarUnit.nautical);
  });

  test('moving the attribution keeps the Android margins', () {
    // maplibre_gl defaults the attribution to the bottom right corner.
    final config = OrnamentConfig({
      'attributionButtonPosition': AttributionButtonPosition.bottomRight.index,
    });
    expect(config.attribution.horizontalMargin, 4);
    expect(config.attribution.verticalMargin, 4);

    // Back to a left corner, it clears the logo again.
    config.applyOptions({
      'attributionButtonPosition': AttributionButtonPosition.bottomLeft.index,
    });
    expect(config.attribution.horizontalMargin, 92);
  });

  test('margins apply to the new position in the same update', () {
    final config = OrnamentConfig({
      'compassViewPosition': CompassViewPosition.topLeft.index,
      'compassViewMargins': _point(30, 40),
    });
    expect(config.compass.margins, const EdgeInsets.fromLTRB(30, 40, 0, 0));
  });

  test('notifies only when an option changes', () {
    final config = OrnamentConfig();
    var notifications = 0;
    config
      ..addListener(() => notifications++)
      ..applyOptions({'compassEnabled': true, 'unrelated': 1});
    expect(notifications, 0);

    config.applyOptions({'compassEnabled': false});
    expect(notifications, 1);

    config.applyOptions({
      'scaleControlUnit': ScaleControlUnit.imperial.index,
      'attributionButtonColor': 0xFF00FF00,
    });
    expect(notifications, 2);

    config.applyOptions({'attributionButtonColor': 0xFF00FF00});
    expect(notifications, 2);
  });

  test('ignores invalid values', () {
    final config = OrnamentConfig({
      'compassEnabled': 'yes',
      'compassViewPosition': 7,
      'logoViewPosition': 'bottomRight',
      'logoViewMargins': [1],
      'scaleControlUnit': -1,
      'attributionButtonColor': '#ff0000',
    });
    expect(config.compassEnabled, isTrue);
    expect(config.compass.position, OrnamentPosition.topRight);
    expect(config.logo.position, OrnamentPosition.bottomLeft);
    expect(config.logo.margins, const EdgeInsets.all(4));
    expect(config.scaleBarUnit, ScaleBarUnit.metric);
    expect(config.attributionButtonColor, isNull);
  });
}
