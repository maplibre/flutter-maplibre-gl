import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/features/feature_codec.dart';

Matcher _platformError(String code, [String? message]) =>
    isA<PlatformException>()
        .having((e) => e.code, 'code', code)
        .having((e) => e.message, 'message', message ?? anything);

void main() {
  group('featureIdText', () {
    test('writes ids as the Android SDK hands them over', () {
      expect(featureIdText(null), isNull);
      expect(featureIdText('a'), 'a');
      expect(featureIdText('2'), '2');
      expect(featureIdText(7), '7');
      expect(featureIdText(-3), '-3');
      expect(featureIdText(2.0), '2');
      expect(featureIdText(1.5), '1.5');
    });
  });

  group('featureFromQuery', () {
    test('keeps the id with its type, and drops an empty one', () {
      expect(featureFromQuery({'id': 'x', 'properties': {}})!['id'], 'x');
      expect(featureFromQuery({'id': '2'})!['id'], '2');
      expect(featureFromQuery({'id': 2})!['id'], 2);
      expect(featureFromQuery({'id': 2.0})!['id'], same(2));
      expect(featureFromQuery({'id': 1.5})!['id'], 1.5);
      expect(featureFromQuery({'id': ''}), isNot(contains('id')));
      expect(featureFromQuery({'id': null}), isNot(contains('id')));
    });

    test('always has a type and properties, without the string id marker', () {
      final feature = featureFromQuery({
        'geometry': {
          'type': 'Point',
          'coordinates': [1, 2],
        },
        'properties': {'name': 'a', stringIdMarker: true},
      })!;
      expect(feature['type'], 'Feature');
      expect(feature['properties'], {'name': 'a'});
      expect(feature['geometry'], {
        'type': 'Point',
        'coordinates': [1, 2],
      });
      expect(featureFromQuery({'properties': null})!['properties'], isEmpty);
    });

    test('is null for anything but an object', () {
      expect(featureFromQuery(null), isNull);
      expect(featureFromQuery('feature'), isNull);
    });
  });

  test('featuresOfCollection reads the features of a collection', () {
    expect(
      featuresOfCollection({
        'type': 'FeatureCollection',
        'features': [
          {
            'id': 1,
            'properties': {'cluster': true},
          },
          'not a feature',
        ],
      }),
      [
        {
          'id': 1,
          'type': 'Feature',
          'properties': {'cluster': true},
        },
      ],
    );
    expect(featuresOfCollection(null), isEmpty);
    expect(featuresOfCollection({'features': 3}), isEmpty);
  });

  group('queryFilter', () {
    test('uses an expression array and ignores other values, as Android', () {
      expect(queryFilter(null), isNull);
      expect(queryFilter(true), isNull);
      expect(queryFilter('has'), isNull);
      expect(queryFilter(['has', 'name']), ['has', 'name']);
    });

    test('rejects an array without an operator name', () {
      const message =
          'Invalid filter: An expression starts with the name of its operator.';
      expect(
        () => queryFilter(<Object>[]),
        throwsA(_platformError('INVALID_EXPRESSION', message)),
      );
      expect(
        () => queryFilter([1, 2]),
        throwsA(_platformError('INVALID_EXPRESSION', message)),
      );
    });

    test('rejects text that is not JSON', () {
      expect(queryFilterText(null), isNull);
      expect(queryFilterText('["has","a"]'), ['has', 'a']);
      expect(
        () => queryFilterText('n == 3'),
        throwsA(
          _platformError(
            'INVALID_EXPRESSION',
            'Invalid filter: Not valid JSON.',
          ),
        ),
      );
    });
  });

  test('isDraggable reads the draggable property as Android does', () {
    Map<String, dynamic> withDraggable(Object? value) => {
      'properties': {'draggable': value},
    };
    expect(isDraggable(withDraggable(true)), isTrue);
    expect(isDraggable(withDraggable('TRUE')), isTrue);
    expect(isDraggable(withDraggable(false)), isFalse);
    expect(isDraggable(withDraggable(1)), isFalse);
    expect(isDraggable(withDraggable(null)), isFalse);
    expect(isDraggable({'properties': null}), isFalse);
  });

  test('isJsonState refuses what JSON cannot carry', () {
    expect(
      isJsonState({
        'a': 1,
        'b': [true, null, 'x'],
        'c': {'d': 1.5},
      }),
      isTrue,
    );
    expect(isJsonState({'a': double.nan}), isFalse);
    expect(
      isJsonState({
        'a': [double.infinity],
      }),
      isFalse,
    );
    expect(isJsonState({'a': DateTime(2020)}), isFalse);
    expect(
      isJsonState({
        'a': {1: 'x'},
      }),
      isFalse,
    );
  });

  test('androidImagePixelRatio rounds to a bitmap density', () {
    expect(androidImagePixelRatio(2), 2);
    expect(androidImagePixelRatio(2.625), 2.625);
    expect(androidImagePixelRatio(1.001), 160 / 160);
    expect(androidImagePixelRatio(0), 1 / 160);
  });

  test('errors carry the codes and messages of Android', () {
    expect(
      FeatureErrors.noSource('s'),
      _platformError(
        'SOURCE_NOT_FOUND',
        "Source 's' does not exist in the current style.",
      ),
    );
    expect(
      FeatureErrors.featureStateSourceType('s', 'raster'),
      _platformError(
        'UNSUPPORTED_SOURCE_TYPE',
        "Source 's' is a RasterSource. Feature state only applies to GeoJSON "
            'and vector sources.',
      ),
    );
    expect(
      FeatureErrors.notGeoJson('s', 'getClusterExpansionZoom'),
      _platformError(
        'UNSUPPORTED_SOURCE_TYPE',
        "Source 's' is not a GeoJSON source. getClusterExpansionZoom only "
            'applies to clustered GeoJSON sources.',
      ),
    );
    expect(
      FeatureErrors.styleNotLoaded(),
      _platformError(
        'STYLE_NOT_READY',
        'Style is null or not fully loaded. Has onStyleLoaded() already been '
            'invoked?',
      ),
    );
    expect(
      FeatureErrors.imageRejected('too large'),
      _platformError('IMAGE_ADD_FAILED', 'too large'),
    );
    expect(
      FeatureErrors.imageRejected(''),
      _platformError('IMAGE_ADD_FAILED', 'Failed to add style image.'),
    );
  });
}
