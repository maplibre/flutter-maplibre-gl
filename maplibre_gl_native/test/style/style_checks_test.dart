import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/style/style_checks.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

Matcher _platformError(String code, [String? message]) =>
    isA<PlatformException>()
        .having((e) => e.code, 'code', code)
        .having((e) => e.message, 'message', message ?? anything);

void main() {
  group('sourceJson', () {
    Map<String, Object?> build(Map<String, dynamic> json) =>
        StyleChecks.sourceJson('s', json);

    test('rejects a missing, video or unknown type', () {
      expect(
        () => build({}),
        throwsA(
          _platformError('UNSUPPORTED_SOURCE_TYPE', "Source 's' has no type."),
        ),
      );
      expect(
        () => build({'type': 'video'}),
        throwsA(
          _platformError(
            'UNSUPPORTED_SOURCE_TYPE',
            "Source 's' is a video source. Video sources are only supported "
                'on web.',
          ),
        ),
      );
      expect(
        () => build({'type': 'custom'}),
        throwsA(
          _platformError(
            'UNSUPPORTED_SOURCE_TYPE',
            "Source 's' has the type 'custom', which this platform does not "
                'support.',
          ),
        ),
      );
    });

    test('keeps only the url of a tiled source that has one', () {
      expect(
        build({
          'type': 'vector',
          'url': 'https://example.com/tiles.json',
          'attribution': 'x',
          'minzoom': 3,
        }),
        {'type': 'vector', 'url': 'https://example.com/tiles.json'},
      );
      expect(
        build({'type': 'raster', 'url': 'u', 'tileSize': 512}),
        {'type': 'raster', 'url': 'u', 'tileSize': 512},
      );
      expect(
        build({'type': 'raster-dem', 'url': 'u', 'encoding': 'terrarium'}),
        {'type': 'raster-dem', 'url': 'u'},
      );
    });

    test('builds a tile set with its options', () {
      expect(
        build({
          'type': 'raster-dem',
          'tiles': ['a/{z}/{x}/{y}.png'],
          'bounds': [-10, -100, 10, 50],
          'minzoom': 1,
          'maxzoom': 12,
          'scheme': 'tms',
          'attribution': 'x',
          'encoding': 'terrarium',
          'volatile': true,
        }),
        {
          'type': 'raster-dem',
          'tiles': ['a/{z}/{x}/{y}.png'],
          'bounds': [-10.0, -90.0, 10.0, 50.0],
          'scheme': 'tms',
          'minzoom': 1.0,
          'maxzoom': 12.0,
          'attribution': 'x',
          'encoding': 'terrarium',
          'volatile': true,
        },
      );
    });

    test('rejects properties no source can be built from', () {
      final unbuildable = throwsA(
        _platformError(
          'INVALID_ARGUMENT',
          "Source 's' cannot be built from its properties as a 'vector' "
              'source.',
        ),
      );
      expect(() => build({'type': 'vector'}), unbuildable);
      expect(() => build({'type': 'vector', 'url': ''}), unbuildable);
      expect(
        () => build({
          'type': 'vector',
          'tiles': ['t'],
          'bounds': [1, 2, 3],
        }),
        unbuildable,
      );
      expect(
        () => build({
          'type': 'vector',
          'tiles': ['t'],
          'bounds': [1, 50, 3, 10],
        }),
        unbuildable,
      );
      expect(
        () => build({
          'type': 'vector',
          'tiles': ['t'],
          'minzoom': 300,
        }),
        unbuildable,
      );
      expect(
        () => build({
          'type': 'vector',
          'tiles': ['t'],
          'minzoom': 5,
          'maxzoom': 2,
        }),
        unbuildable,
      );
      expect(
        () => build({
          'type': 'vector',
          'tiles': [1],
        }),
        unbuildable,
      );
      expect(
        () => build({'type': 'vector', 'url': 'u', 'volatile': 'yes'}),
        unbuildable,
      );
    });

    test('builds a GeoJSON source with the options Android reads', () {
      expect(
        build({
          'type': 'geojson',
          'data': 'https://example.com/a.geojson',
          'cluster': true,
          'clusterRadius': 40.0,
          'tolerance': 1,
          'attribution': 'ignored',
          'filter': ['==', 'a', 1],
          'clusterProperties': {
            'sum': [
              '+',
              ['get', 'n'],
            ],
            'bad': ['+'],
          },
        }),
        {
          'type': 'geojson',
          'data': 'https://example.com/a.geojson',
          'clusterRadius': 40,
          'cluster': true,
          'tolerance': 1.0,
          'clusterProperties': {
            'sum': [
              '+',
              ['get', 'n'],
            ],
          },
        },
      );
    });

    test('rejects a GeoJSON source without data', () {
      final unbuildable = throwsA(_platformError('INVALID_ARGUMENT'));
      expect(() => build({'type': 'geojson'}), unbuildable);
      expect(() => build({'type': 'geojson', 'data': ''}), unbuildable);
      expect(
        () => build({'type': 'geojson', 'data': 'u', 'cluster': 1}),
        unbuildable,
      );
    });

    test('builds an image source only with a url and four corners', () {
      final corners = [
        [0, 1],
        [1, 1],
        [1, 0],
        [0, 0],
      ];
      expect(build({'type': 'image', 'url': 'u', 'coordinates': corners}), {
        'type': 'image',
        'url': 'u',
        'coordinates': [
          [0.0, 1.0],
          [1.0, 1.0],
          [1.0, 0.0],
          [0.0, 0.0],
        ],
      });
      expect(
        () => build({'type': 'image', 'coordinates': corners}),
        throwsA(_platformError('INVALID_ARGUMENT')),
      );
      expect(
        () => build({
          'type': 'image',
          'url': 'u',
          'coordinates': [
            ...corners.take(3),
            [0, 91],
          ],
        }),
        throwsA(_platformError('INVALID_ARGUMENT')),
      );
    });
  });

  test('sourceTypeName names the style-spec types only', () {
    expect(StyleChecks.sourceTypeName(mln.StyleSourceType.geoJson), 'geojson');
    expect(
      StyleChecks.sourceTypeName(mln.StyleSourceType.rasterDem),
      'raster-dem',
    );
    expect(StyleChecks.sourceTypeName(mln.StyleSourceType.customVector), null);
  });

  test('canDraw pairs layers with the tiles their source makes', () {
    expect(StyleChecks.canDraw('fill', 'vector'), isTrue);
    expect(StyleChecks.canDraw('fill', 'raster'), isFalse);
    expect(StyleChecks.canDraw('raster', 'image'), isTrue);
    expect(StyleChecks.canDraw('raster', 'geojson'), isFalse);
    expect(StyleChecks.canDraw('hillshade', 'raster-dem'), isTrue);
    expect(StyleChecks.canDraw('color-relief', 'raster'), isFalse);
    expect(StyleChecks.canDraw('background', 'anything'), isTrue);
  });

  test('knownProperties keeps the properties of the type, in name order', () {
    expect(
      StyleChecks.knownProperties('line', {
        'line-width': 2,
        'fill-color': 'red',
        'line-color': 'blue',
        'visibility': 'none',
      }),
      ['line-color', 'line-width', 'visibility'],
    );
    expect(StyleChecks.knownProperties('custom', {'a': 1}), isNull);
  });

  test('hexColorError rejects hex colors with other digits or lengths', () {
    expect(StyleChecks.hexColorError('line-color', '#abc'), isNull);
    expect(StyleChecks.hexColorError('line-color', '#AABBCCDD'), isNull);
    expect(StyleChecks.hexColorError('line-color', 'red'), isNull);
    expect(StyleChecks.hexColorError('line-width', '#ggg'), isNull);
    expect(
      StyleChecks.hexColorError('line-color', '#ggg'),
      "Could not parse color from value '#ggg'.",
    );
    expect(StyleChecks.hexColorError('fill-color', '#12345'), isNotNull);
  });

  test('localPropertyError finds the first value MapLibre cannot get', () {
    final properties = {
      'line-color': '#zzz',
      'line-width': double.nan,
      'line-blur': null,
      'line-cap': 'round',
    };
    final names = ['line-blur', 'line-cap', 'line-color', 'line-width'];
    expect(
      StyleChecks.localPropertyError(names, properties),
      (index: 2, reason: "Could not parse color from value '#zzz'."),
    );
    expect(
      StyleChecks.localPropertyError(['line-width'], properties)?.reason,
      'A number is NaN or infinite, which JSON cannot hold.',
    );
    expect(StyleChecks.localPropertyError(['line-cap'], properties), isNull);
  });

  test('propertyReason drops the property name MapLibre starts with', () {
    expect(
      StyleChecks.propertyReason(
        'line-width value must be a number',
        'line-width',
      ),
      'value must be a number',
    );
    expect(
      StyleChecks.propertyReason('  ', 'line-width'),
      'MapLibre rejected the value.',
    );
  });

  test('filterError takes expressions, booleans and null', () {
    expect(StyleChecks.filterError(null), isNull);
    expect(StyleChecks.filterError(false), isNull);
    expect(StyleChecks.filterError(['==', 'a', 1]), isNull);
    expect(
      StyleChecks.filterError([1, 2]),
      'An expression starts with the name of its operator.',
    );
    expect(StyleChecks.filterError(<Object>[]), isNotNull);
    expect(
      StyleChecks.filterError('x'),
      'A filter is an expression array or a boolean.',
    );
  });

  test('zoomRangeError checks bounds and order', () {
    expect(StyleChecks.zoomRangeError(0, 24), isNull);
    expect(
      StyleChecks.zoomRangeError(5, 2),
      _platformError(
        'INVALID_ARGUMENT',
        'Invalid zoom range [5.0, 2.0]: both must be within 0 and 24, with '
            'minzoom not above maxzoom.',
      ),
    );
    expect(StyleChecks.zoomRangeError(-1, 2), isNotNull);
    expect(StyleChecks.zoomRangeError(double.nan, 2), isNotNull);
    expect(StyleChecks.zoomRangeError(0, 25), isNotNull);
  });

  test('lightError takes constants only', () {
    expect(
      StyleChecks.lightError({
        'anchor': 'map',
        'position': [1, 2, 3],
        'color': 'red',
        'intensity': 0.4,
      }),
      isNull,
    );
    expect(
      StyleChecks.lightError({
        'anchor': ['get', 'x'],
      }),
      _platformError(
        'INVALID_ARGUMENT',
        "Invalid 'anchor' in 'light'. MapLibre Native takes constant light "
            'values only, not expressions.',
      ),
    );
    expect(
      StyleChecks.lightError({
        'position': [1, 2],
      }),
      isNotNull,
    );
    expect(StyleChecks.lightError({'color': 1}), isNotNull);
    expect(StyleChecks.lightError({'intensity': '1'}), isNotNull);
  });

  test('mergeLight changes only the members given', () {
    expect(
      StyleChecks.mergeLight(
        {'anchor': 'map', 'intensity': 0.2},
        {
          'intensity': 0.8,
          'color': null,
        },
      ),
      {'anchor': 'map', 'intensity': 0.8},
    );
    expect(StyleChecks.mergeLight(null, {'color': 'red'}), {'color': 'red'});
  });

  test('globalStateValue keeps JSON and rejects anything else', () {
    expect(
      StyleChecks.globalStateValue('a', {
        'b': [1, 2.5, null],
      }),
      {
        'b': [1, 2.5, null],
      },
    );
    expect(
      () => StyleChecks.globalStateValue('a', double.infinity),
      throwsA(
        _platformError(
          'INVALID_ARGUMENT',
          "The value of global state property 'a' is not valid JSON: it "
              'holds a non-finite number, or a value of a type JSON cannot '
              'carry.',
        ),
      ),
    );
    expect(
      () => StyleChecks.globalStateValue('a', const LatLng(1, 2)),
      throwsA(_platformError('INVALID_ARGUMENT')),
    );
  });

  test('corners go clockwise from the top left and must be finite', () {
    const quad = LatLngQuad(
      topLeft: LatLng(1, 0),
      topRight: LatLng(1, 1),
      bottomRight: LatLng(0, 1),
      bottomLeft: LatLng(0, 0),
    );
    expect(StyleChecks.corners(quad), [
      const mln.LatLng(latitude: 1),
      const mln.LatLng(latitude: 1, longitude: 1),
      const mln.LatLng(longitude: 1),
      const mln.LatLng(),
    ]);
    expect(
      () => StyleChecks.corners(
        const LatLngQuad(
          topLeft: LatLng(double.nan, 0),
          topRight: LatLng(1, 1),
          bottomRight: LatLng(0, 1),
          bottomLeft: LatLng(0, 0),
        ),
      ),
      throwsA(
        _platformError(
          'INVALID_ARGUMENT',
          'Latitude and longitude must be finite numbers.',
        ),
      ),
    );
  });

  group('layerProperties', () {
    test('answers in the shape of the Android backend', () {
      final properties = StyleChecks.layerProperties(
        {
          'id': 'l',
          'type': 'line',
          'source': 's',
          'source-layer': '',
          'minzoom': 0,
          'maxzoom': 24,
          'filter': ['==', 'a', 1.0],
          'metadata': {'x': 1},
          'paint': {'line-width': 2.0, 'line-unknown': 1},
          'layout': {'line-cap': 'round'},
        },
        hasFilter: false,
      );
      expect(properties, {
        'id': 'l',
        'type': 'line',
        'source': 's',
        'filter': ['==', 'a', 1],
        'paint': {'line-width': 2},
        'layout': {'line-cap': 'round', 'visibility': 'visible'},
      });
      expect(properties['paint']['line-width'], isA<int>());
    });

    test('reads the filter as it was set and drops the always-true one', () {
      final layer = {
        'id': 'l',
        'type': 'fill',
        'source': 's',
        'minzoom': 2.5,
        'maxzoom': 10,
        'filter': true,
        'layout': {'visibility': 'none'},
      };
      expect(StyleChecks.layerProperties(layer, hasFilter: false), {
        'id': 'l',
        'type': 'fill',
        'source': 's',
        'minzoom': 2.5,
        'maxzoom': 10,
        'paint': <String, Object?>{},
        'layout': {'visibility': 'none'},
      });
      expect(
        StyleChecks.layerProperties(
          layer,
          hasFilter: true,
          filter: [
            'has',
            'name',
          ],
        )['filter'],
        ['has', 'name'],
      );
      expect(
        StyleChecks.layerProperties(layer, hasFilter: true)['filter'],
        isNull,
      );
    });

    test('leaves a layer of another type as MapLibre writes it', () {
      expect(
        StyleChecks.layerProperties({
          'id': 'c',
          'type': 'custom',
          'x': 1.0,
        }, hasFilter: false),
        {'id': 'c', 'type': 'custom', 'x': 1},
      );
    });
  });
}
