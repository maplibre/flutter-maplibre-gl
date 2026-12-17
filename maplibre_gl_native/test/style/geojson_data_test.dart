import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/style/geojson_data.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

Map<String, Object?> _point(Object? id, [double x = 0]) => {
  'type': 'Feature',
  'id': ?id,
  'properties': {'x': x},
  'geometry': {
    'type': 'Point',
    'coordinates': [x, 0],
  },
};

Matcher _invalidGeoJson(String message) => isA<PlatformException>()
    .having((e) => e.code, 'code', 'INVALID_GEOJSON')
    .having((e) => e.message, 'message', message);

void main() {
  group('GeoJsonData.source', () {
    test('passes valid data through as plain JSON', () {
      final data = {
        'type': 'FeatureCollection',
        'features': [_point(1)],
      };
      expect(
        GeoJsonData.source('s', data, generateIds: false),
        same(data),
      );
    });

    test('reads objects as their toJson', () {
      final data = {
        'type': 'Point',
        'coordinates': const LatLng(1, 2).toGeoJsonCoordinates(),
      };
      expect(GeoJsonData.source('s', data, generateIds: false), {
        'type': 'Point',
        'coordinates': [2.0, 1.0],
      });
    });

    test('answers INVALID_GEOJSON for data that is not GeoJSON', () {
      expect(
        () => GeoJsonData.source('s', {'type': 'Nope'}, generateIds: false),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'INVALID_GEOJSON',
          ),
        ),
      );
    });

    test('answers INVALID_GEOJSON for a number JSON cannot hold', () {
      expect(
        () => GeoJsonData.source(
          's',
          {
            'type': 'Feature',
            'properties': {'x': double.nan},
            'geometry': {
              'type': 'Point',
              'coordinates': [0, 0],
            },
          },
          generateIds: false,
        ),
        throwsA(
          _invalidGeoJson(
            "The data for source 's' is not GeoJSON: A number is NaN or "
            'infinite, which JSON cannot hold.',
          ),
        ),
      );
    });

    test('numbers the features with generateId', () {
      final data = GeoJsonData.source('s', {
        'type': 'FeatureCollection',
        'features': [_point('a'), _point(null)],
      }, generateIds: true);
      expect(
        [
          for (final feature in (data! as Map)['features'] as List)
            feature['id'],
        ],
        [0, 1],
      );
      expect(
        (GeoJsonData.source('s', _point('a'), generateIds: true)! as Map)['id'],
        0,
      );
    });
  });

  test('GeoJsonData.feature takes a Feature only', () {
    expect(GeoJsonData.feature('s', _point(1)), _point(1));
    expect(
      () => GeoJsonData.feature('s', {
        'type': 'Point',
        'coordinates': [0, 0],
      }),
      throwsA(
        _invalidGeoJson(
          "The feature for source 's' is not a GeoJSON Feature: It is a "
          'Point, not a Feature.',
        ),
      ),
    );
  });

  test('GeoJsonData.text decodes and checks JSON text', () {
    expect(
      GeoJsonData.text(
        's',
        '{"type":"Point","coordinates":[1,2]}',
        generateIds: false,
      ),
      {
        'type': 'Point',
        'coordinates': [1, 2],
      },
    );
    expect(
      () => GeoJsonData.text('s', '{', generateIds: false),
      throwsA(
        _invalidGeoJson(
          "The data for source 's' is not GeoJSON: Not valid JSON.",
        ),
      ),
    );
  });

  group('GeoJsonFeatures', () {
    test('replaces the first feature with the same id, as text', () {
      final features = GeoJsonFeatures.parse({
        'type': 'FeatureCollection',
        'bbox': [0, 0, 1, 1],
        'features': [_point(2), _point('a'), _point('2')],
      })!;
      expect(features.replace(_point('2', 5)), isTrue);
      expect(features.toJson(), {
        'type': 'FeatureCollection',
        'bbox': [0, 0, 1, 1],
        'features': [_point('2', 5), _point('a'), _point('2')],
      });
    });

    test('changes nothing for an id it lacks or a feature without id', () {
      final features = GeoJsonFeatures.parse({
        'type': 'FeatureCollection',
        'features': [_point(1)],
      })!;
      expect(features.replace(_point(3)), isFalse);
      expect(features.replace(_point(null)), isFalse);
      expect(features.toJson()['features'], [_point(1)]);
    });

    test('wraps a lone Feature and refuses other data', () {
      final features = GeoJsonFeatures.parse(_point(1))!;
      expect(features.replace(_point(1, 4)), isTrue);
      expect(features.toJson(), {
        'type': 'FeatureCollection',
        'features': [_point(1, 4)],
      });
      expect(
        GeoJsonFeatures.parse({
          'type': 'Point',
          'coordinates': [0, 0],
        }),
        isNull,
      );
      expect(GeoJsonFeatures.parse('https://example.com'), isNull);
    });

    test('does not change the data it was given', () {
      final data = {
        'type': 'FeatureCollection',
        'features': [_point(1)],
      };
      GeoJsonFeatures.parse(data)!.replace(_point(1, 9));
      expect(data['features'], [_point(1)]);
    });
  });
}
