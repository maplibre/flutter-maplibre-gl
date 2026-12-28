import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/global/offline_codec.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

Matcher platformError(String code, [Object? message = anything]) =>
    isA<PlatformException>()
        .having((e) => e.code, 'code', code)
        .having((e) => e.message, 'message', message);

OfflineRegionDefinition definition({
  String style = 'https://example.com/style.json',
  LatLng southwest = const LatLng(1, 2),
  LatLng northeast = const LatLng(3, 4),
  double minZoom = 0,
  double maxZoom = 10,
  bool includeIdeographs = false,
}) => OfflineRegionDefinition(
  bounds: LatLngBounds(southwest: southwest, northeast: northeast),
  mapStyleUrl: style,
  minZoom: minZoom,
  maxZoom: maxZoom,
  includeIdeographs: includeIdeographs,
);

/// The bounds of a definition of a box.
mln.LatLngBounds boundsOf(mln.OfflineRegionDefinition definition) =>
    (definition.shape as mln.OfflineRegionDefinitionShapeBounds).value;

/// [definition] with the given fields replaced. The library's definition
/// has no `copyWith`, nor equality.
mln.OfflineRegionDefinition copy(
  mln.OfflineRegionDefinition definition, {
  String? styleUrl,
  double? minZoom,
  double? maxZoom,
  bool? includeIdeographs,
  mln.LatLngBounds? bounds,
}) => mln.OfflineRegionDefinition(
  styleUrl: styleUrl ?? definition.styleUrl,
  minZoom: minZoom ?? definition.minZoom,
  maxZoom: maxZoom ?? definition.maxZoom,
  pixelRatio: definition.pixelRatio,
  includeIdeographs: includeIdeographs ?? definition.includeIdeographs,
  shape: bounds == null
      ? definition.shape
      : mln.OfflineRegionDefinitionShapeBounds(bounds),
);

/// The fields of [definition], to compare.
Object fields(mln.OfflineRegionDefinition definition) => (
  styleUrl: definition.styleUrl,
  bounds: boundsOf(definition),
  minZoom: definition.minZoom,
  maxZoom: definition.maxZoom,
  pixelRatio: definition.pixelRatio,
  includeIdeographs: definition.includeIdeographs,
);

void main() {
  group('checkRegionDefinition', () {
    test('accepts a downloadable definition', () {
      checkRegionDefinition(definition());
    });

    test('rejects a style URL without a scheme', () {
      expect(
        () => checkRegionDefinition(definition(style: 'assets/style.json')),
        throwsA(
          platformError(
            'INVALID_REGION_DEFINITION',
            'mapStyleUrl must be a URL with a scheme, such as https:, '
                'got "assets/style.json".',
          ),
        ),
      );
    });

    test('rejects bounds that are not finite', () {
      expect(
        () => checkRegionDefinition(
          definition(southwest: const LatLng(0, double.infinity)),
        ),
        throwsA(platformError('INVALID_REGION_DEFINITION')),
      );
    });

    test('rejects an inverted or negative zoom range', () {
      for (final (min, max) in [(5.0, 4.0), (-1.0, 4.0), (0.0, 1 / 0)]) {
        expect(
          () => checkRegionDefinition(definition(minZoom: min, maxZoom: max)),
          throwsA(platformError('INVALID_REGION_DEFINITION')),
        );
      }
    });
  });

  group('metadata', () {
    test('jsonMetadata stores bytes as a list of numbers', () {
      expect(
        jsonMetadata({
          'b': Uint8List.fromList([1, 2]),
        }),
        {
          'b': [1, 2],
        },
      );
    });

    test('jsonMetadata rejects what JSON cannot hold', () {
      expect(
        () => jsonMetadata({'n': double.nan}),
        throwsA(platformError('INVALID_ARGUMENT')),
      );
    });

    test('round-trips through UTF-8 JSON', () {
      final metadata = {'name': 'Zürich', 'version': 2, 'ratio': 2.5};
      final decoded = decodeMetadata(encodeMetadata(metadata));
      expect(decoded, metadata);
      expect(decoded['version'], isA<int>());
    });

    test('reads what is not a JSON object as an empty map', () {
      for (final text in ['', 'null', '[]', '"name"', 'not json']) {
        final decoded = decodeMetadata(utf8.encode(text));
        expect(decoded, isEmpty, reason: text);
        decoded['added'] = true;
      }
    });

    test('reads malformed UTF-8 with replacement characters', () {
      final bytes = Uint8List.fromList([
        ...utf8.encode('{"a":"'),
        0xff,
        ...utf8.encode('"}'),
      ]);
      expect(decodeMetadata(bytes), {'a': '�'});
    });
  });

  group('nativeDefinition', () {
    test('sorts the longitudes of a box across the antimeridian', () {
      final native = nativeDefinition(
        definition(
          southwest: const LatLng(1, 170),
          northeast: const LatLng(3, -170),
          includeIdeographs: true,
        ),
        2,
      );
      expect(
        fields(native),
        fields(
          const mln.OfflineRegionDefinition(
            styleUrl: 'https://example.com/style.json',
            shape: mln.OfflineRegionDefinitionShapeBounds(
              mln.LatLngBounds(
                southwest: mln.LatLng(latitude: 1, longitude: -170),
                northeast: mln.LatLng(latitude: 3, longitude: 170),
              ),
            ),
            maxZoom: 10,
            pixelRatio: 2,
            includeIdeographs: true,
          ),
        ),
      );
    });
  });

  group('regions', () {
    const tilePyramid = mln.OfflineRegionDefinition(
      styleUrl: 'https://example.com/style.json',
      shape: mln.OfflineRegionDefinitionShapeBounds(
        mln.LatLngBounds(
          southwest: mln.LatLng(latitude: 1, longitude: 2),
          northeast: mln.LatLng(latitude: 3, longitude: 4),
        ),
      ),
      minZoom: 1,
      maxZoom: 10,
      pixelRatio: 2,
    );

    test('regionFromNative reads id, definition and metadata', () {
      final region = regionFromNative(
        mln.OfflineRegionInfo(
          id: 7,
          definition: tilePyramid,
          metadata: encodeMetadata({'name': 'a'}),
        ),
      );
      expect(region.id, 7);
      expect(region.metadata, {'name': 'a'});
      expect(region.definition.toMap(), {
        'bounds': [
          [1.0, 2.0],
          [3.0, 4.0],
        ],
        'mapStyleUrl': 'https://example.com/style.json',
        'minZoom': 1.0,
        'maxZoom': 10.0,
        'includeIdeographs': false,
      });
    });

    test('a geometry region reports the bounds of its geometry', () {
      final region = regionFromNative(
        mln.OfflineRegionInfo(
          id: 1,
          definition: const mln.OfflineRegionDefinition(
            styleUrl: 'https://example.com/style.json',
            shape: mln.OfflineRegionDefinitionShapeGeometry({
              'type': 'Polygon',
              'coordinates': [
                [
                  [10, 40],
                  [12, 41],
                  [11, 45],
                  [10, 40],
                ],
              ],
            }),
            maxZoom: 5,
          ),
        ),
      );
      expect(region.definition.bounds.southwest, const LatLng(40, 10));
      expect(region.definition.bounds.northeast, const LatLng(45, 12));
      expect(region.metadata, isEmpty);
    });

    test('sameArea compares style, ideographs, zooms and bounds', () {
      final wanted = nativeDefinition(
        definition(minZoom: 1, maxZoom: 10 + 1e-12),
        1,
      );
      expect(sameArea(tilePyramid, wanted), isTrue);
      final bounds = boundsOf(wanted);
      // Each differs from the stored area in one field only.
      final others = {
        'includeIdeographs': copy(wanted, includeIdeographs: true),
        'minZoom': copy(wanted, minZoom: 2),
        'maxZoom': copy(wanted, maxZoom: 11),
        'styleUrl': copy(wanted, styleUrl: 'https://other'),
        'south': copy(
          wanted,
          bounds: bounds.copyWith(
            southwest: bounds.southwest.copyWith(latitude: 0),
          ),
        ),
        'west': copy(
          wanted,
          bounds: bounds.copyWith(
            southwest: bounds.southwest.copyWith(longitude: 1),
          ),
        ),
        'north': copy(
          wanted,
          bounds: bounds.copyWith(
            northeast: bounds.northeast.copyWith(latitude: 5),
          ),
        ),
        'east': copy(
          wanted,
          bounds: bounds.copyWith(
            northeast: bounds.northeast.copyWith(longitude: 6),
          ),
        ),
      };
      for (final MapEntry(key: field, value: other) in others.entries) {
        expect(sameArea(tilePyramid, other), isFalse, reason: field);
      }
    });
  });

  group('statusFromNative', () {
    test('computes progress and completion from the resource counts', () {
      final status = statusFromNative(
        const mln.OfflineRegionStatus(
          completedResourceCount: 5,
          requiredResourceCount: 20,
          completedResourceSize: 1000,
        ),
      );
      expect(status.downloadProgress, 25.0);
      expect(status.isComplete, isFalse);
      expect(status.completedResourceSize, 1000);
    });

    test('reports no progress without required resources', () {
      final status = statusFromNative(const mln.OfflineRegionStatus());
      expect(status.downloadProgress, 0.0);
      expect(status.isComplete, isTrue);
    });
  });

  group('argument checks', () {
    test('a negative tile count limit', () {
      checkTileCountLimit(0);
      expect(
        () => checkTileCountLimit(-1),
        throwsA(
          platformError('INVALID_ARGUMENT', 'limit must be >= 0 (got -1)'),
        ),
      );
    });

    test('a negative ambient cache size', () {
      expect(
        () => checkAmbientCacheSize(-5),
        throwsA(
          platformError('INVALID_ARGUMENT', 'bytes must be >= 0 (got -5)'),
        ),
      );
    });

    test('request limits out of range, maxRequests first', () {
      checkMaxConcurrentRequests(null, null);
      checkMaxConcurrentRequests(1, 2147483647);
      expect(
        () => checkMaxConcurrentRequests(0, 0),
        throwsA(
          platformError('INVALID_ARGUMENT', 'maxRequests must be >= 1 (got 0)'),
        ),
      );
      expect(
        () => checkMaxConcurrentRequests(null, 2147483648),
        throwsA(
          platformError(
            'INVALID_ARGUMENT',
            'maxRequestsPerHost must be <= 2147483647 (got 2147483648)',
          ),
        ),
      );
    });
  });

  group('nativeFailure', () {
    test('maps a missing region to REGION_NOT_FOUND', () {
      final error = nativeFailure(
        'OFFLINE_DATABASE_ERROR',
        const mln.MaplibreException(mln.Status.notFound, 'gone'),
        StackTrace.empty,
        regionId: 3,
      );
      expect(
        error,
        platformError(
          'REGION_NOT_FOUND',
          'There is no offline region with id 3.',
        ),
      );
    });

    test('maps other native failures to the call code', () {
      expect(
        nativeFailure(
          'AMBIENT_CACHE_ERROR',
          const mln.MaplibreException(mln.Status.nativeError, 'disk full'),
          StackTrace.empty,
        ),
        platformError('AMBIENT_CACHE_ERROR', 'disk full'),
      );
    });

    test('maps anything else to error', () {
      expect(
        nativeFailure('X', StateError('boom'), StackTrace.empty),
        platformError('error', 'Bad state: boom'),
      );
    });
  });
}
