import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// The error codes of the offline calls and download events, the same as the
/// Android backend's (`OfflineManagerUtils` and `GlobalHostApi`).
abstract final class OfflineErrors {
  static const regionNotFound = 'REGION_NOT_FOUND';
  static const offlineDatabaseError = 'OFFLINE_DATABASE_ERROR';
  static const ambientCacheError = 'AMBIENT_CACHE_ERROR';
  static const invalidRegionDefinition = 'INVALID_REGION_DEFINITION';
  static const tileCountLimitExceeded = 'TILE_COUNT_LIMIT_EXCEEDED';
  static const regionDeleted = 'REGION_DELETED';
  static const regionReplaced = 'REGION_REPLACED';
  static const databaseReset = 'DATABASE_RESET';
  static const invalidArgument = 'INVALID_ARGUMENT';

  /// An unexpected failure, as Android reports what its handlers throw.
  static const error = 'error';
}

/// The REGION_NOT_FOUND error for [id], with Android's message.
PlatformException regionNotFound(int id) => PlatformException(
  code: OfflineErrors.regionNotFound,
  message: 'There is no offline region with id $id.',
);

/// The text of a native failure: the library's diagnostic, or its status.
String nativeMessage(mln.MaplibreException error) =>
    error.diagnostic.isEmpty ? '${error.status}' : error.diagnostic;

/// [error], thrown by a call whose native failures answer [code], as the
/// error Android answers: REGION_NOT_FOUND for a missing [regionId], [code]
/// for any other native failure, and `error` for anything else.
PlatformException nativeFailure(
  String code,
  Object error,
  StackTrace stack, {
  int? regionId,
}) {
  if (error is PlatformException) return error;
  if (error is mln.MaplibreException) {
    if (regionId != null && error.status == mln.Status.notFound) {
      return regionNotFound(regionId);
    }
    return PlatformException(code: code, message: nativeMessage(error));
  }
  return PlatformException(
    code: OfflineErrors.error,
    message: '$error',
    details: '$stack',
  );
}

/// Throws INVALID_REGION_DEFINITION for a [definition] MapLibre cannot
/// download, with the messages of `maplibre_gl`'s Android and iOS platform.
void checkRegionDefinition(OfflineRegionDefinition definition) {
  final OfflineRegionDefinition(:bounds, :minZoom, :maxZoom) = definition;
  final String? reason;
  if (Uri.tryParse(definition.mapStyleUrl)?.hasScheme != true) {
    reason =
        'mapStyleUrl must be a URL with a scheme, such as https:, '
        'got "${definition.mapStyleUrl}".';
  } else if (![
    bounds.southwest.latitude,
    bounds.southwest.longitude,
    bounds.northeast.latitude,
    bounds.northeast.longitude,
  ].every((value) => value.isFinite)) {
    reason = 'The bounds must be finite, got $bounds.';
  } else if (!minZoom.isFinite ||
      !maxZoom.isFinite ||
      minZoom < 0 ||
      minZoom > maxZoom) {
    reason =
        'minZoom and maxZoom must be finite, 0 or more, and minZoom not '
        'above maxZoom, got $minZoom and $maxZoom.';
  } else {
    reason = null;
  }
  if (reason != null) {
    throw PlatformException(
      code: OfflineErrors.invalidRegionDefinition,
      message: reason,
    );
  }
}

/// [metadata] as the JSON values the database stores, so a `Uint8List`, for
/// instance, becomes a list of numbers, as on Android.
///
/// Throws INVALID_ARGUMENT when [metadata] cannot be encoded as JSON.
Map<String, dynamic> jsonMetadata(Map<String, dynamic> metadata) {
  try {
    return (json.decode(json.encode(metadata)) as Map).cast();
    // The error of jsonEncode, for a value it cannot write.
    // ignore: avoid_catching_errors
  } on JsonUnsupportedObjectError catch (e) {
    throw PlatformException(
      code: OfflineErrors.invalidArgument,
      message: 'The offline region metadata is not JSON-encodable: $e',
    );
  }
}

/// The bytes the database stores for [metadata]: UTF-8 JSON, as Android
/// writes it.
Uint8List encodeMetadata(Map<String, dynamic> metadata) =>
    utf8.encode(json.encode(metadata));

/// The metadata stored as [bytes]. Bytes that are not a JSON object, such as
/// `[]` or what another tool wrote into a merged database, read as an empty
/// map, as on Android and iOS.
Map<String, dynamic> decodeMetadata(Uint8List bytes) {
  if (bytes.isEmpty) return <String, dynamic>{};
  try {
    // Java's String reads malformed UTF-8 as replacement characters too.
    final value = json.decode(utf8.decode(bytes, allowMalformed: true));
    if (value is Map<String, dynamic>) return value;
  } on FormatException {
    // Not JSON.
  }
  return <String, dynamic>{};
}

/// [definition] as the library takes it, for images at [pixelRatio].
///
/// The corners are sorted, as Android's `LatLngBounds.Builder` sorts them: a
/// box across the antimeridian becomes the box between its longitudes, as on
/// Android. [LatLng] already clamps latitudes and wraps longitudes, so the
/// bounds always fit the world, which Android checks.
mln.OfflineRegionDefinition nativeDefinition(
  OfflineRegionDefinition definition,
  double pixelRatio,
) {
  final OfflineRegionDefinition(:bounds) = definition;
  final latitudes = [bounds.southwest.latitude, bounds.northeast.latitude];
  final longitudes = [bounds.southwest.longitude, bounds.northeast.longitude];
  return mln.OfflineRegionDefinition(
    styleUrl: definition.mapStyleUrl,
    shape: mln.OfflineRegionDefinitionShapeBounds(
      mln.LatLngBounds(
        southwest: mln.LatLng(
          latitude: latitudes.reduce(math.min),
          longitude: longitudes.reduce(math.min),
        ),
        northeast: mln.LatLng(
          latitude: latitudes.reduce(math.max),
          longitude: longitudes.reduce(math.max),
        ),
      ),
    ),
    minZoom: definition.minZoom,
    maxZoom: definition.maxZoom,
    pixelRatio: pixelRatio,
    includeIdeographs: definition.includeIdeographs,
  );
}

/// What a stored definition covers, in the terms of [OfflineRegionDefinition].
typedef _Area = ({
  String styleUrl,
  mln.LatLngBounds bounds,
  double minZoom,
  double maxZoom,
  bool includeIdeographs,
});

_Area _area(mln.OfflineRegionDefinition definition) => (
  styleUrl: definition.styleUrl,
  bounds: switch (definition.shape) {
    mln.OfflineRegionDefinitionShapeBounds(:final value) => value,
    // Android reports a geometry region by the bounds of its geometry.
    mln.OfflineRegionDefinitionShapeGeometry(:final value) => geometryBounds(
      value,
    ),
    mln.OfflineRegionDefinitionShapeUnknown(:final tag) => throw StateError(
      'Offline region definition type $tag is not supported.',
    ),
  },
  minZoom: definition.minZoom,
  maxZoom: definition.maxZoom,
  includeIdeographs: definition.includeIdeographs,
);

/// The bounds of a GeoJSON [geometry], or empty bounds at 0, 0 when it has
/// no position.
mln.LatLngBounds geometryBounds(Object? geometry) {
  var south = double.infinity;
  var west = double.infinity;
  var north = double.negativeInfinity;
  var east = double.negativeInfinity;
  void visit(Object? node) {
    if (node is Map) {
      visit(node['coordinates']);
      visit(node['geometries']);
      visit(node['geometry']);
    } else if (node is List) {
      if (node.length >= 2 && node[0] is num && node[1] is num) {
        final longitude = (node[0] as num).toDouble();
        final latitude = (node[1] as num).toDouble();
        south = math.min(south, latitude);
        north = math.max(north, latitude);
        west = math.min(west, longitude);
        east = math.max(east, longitude);
      } else {
        node.forEach(visit);
      }
    }
  }

  visit(geometry);
  if (!south.isFinite) return const mln.LatLngBounds();
  return mln.LatLngBounds(
    southwest: mln.LatLng(latitude: south, longitude: west),
    northeast: mln.LatLng(latitude: north, longitude: east),
  );
}

/// [info] as `maplibre_gl` reports a region.
OfflineRegion regionFromNative(mln.OfflineRegionInfo info) {
  final area = _area(info.definition);
  final mln.LatLngBounds(:southwest, :northeast) = area.bounds;
  return OfflineRegion(
    id: info.id,
    definition: OfflineRegionDefinition(
      bounds: LatLngBounds(
        southwest: LatLng(southwest.latitude, southwest.longitude),
        northeast: LatLng(northeast.latitude, northeast.longitude),
      ),
      mapStyleUrl: area.styleUrl,
      minZoom: area.minZoom,
      maxZoom: area.maxZoom,
      includeIdeographs: area.includeIdeographs,
    ),
    metadata: decodeMetadata(info.metadata),
  );
}

/// Whether [existing] covers the same area as [wanted]: the same style,
/// ideograph setting, zoom range and bounds, as Android compares them before
/// a download replaces a region.
bool sameArea(
  mln.OfflineRegionDefinition existing,
  mln.OfflineRegionDefinition wanted,
) {
  if (existing.shape is mln.OfflineRegionDefinitionShapeUnknown) return false;
  final area = _area(existing);
  final wantedArea = _area(wanted);
  // Coordinates and zooms may have gone through JSON, so they are compared
  // with a small tolerance, as on Android and iOS.
  bool close(double a, double b) => (a - b).abs() < 1e-9;
  return area.styleUrl == wantedArea.styleUrl &&
      area.includeIdeographs == wantedArea.includeIdeographs &&
      close(area.minZoom, wantedArea.minZoom) &&
      close(area.maxZoom, wantedArea.maxZoom) &&
      close(
        area.bounds.northeast.latitude,
        wantedArea.bounds.northeast.latitude,
      ) &&
      close(
        area.bounds.southwest.latitude,
        wantedArea.bounds.southwest.latitude,
      ) &&
      close(
        area.bounds.northeast.longitude,
        wantedArea.bounds.northeast.longitude,
      ) &&
      close(
        area.bounds.southwest.longitude,
        wantedArea.bounds.southwest.longitude,
      );
}

/// Whether [status] counts every resource the region needs, as Android's
/// `OfflineRegionStatus.isComplete` counts it.
bool isStatusComplete(mln.OfflineRegionStatus status) =>
    status.completedResourceCount >= status.requiredResourceCount;

/// The progress of a download in percent, as Android computes it.
double downloadProgress(mln.OfflineRegionStatus status) =>
    status.requiredResourceCount > 0
    ? 100.0 * status.completedResourceCount / status.requiredResourceCount
    : 0.0;

/// [status] as `getOfflineRegionStatus` reports it.
OfflineRegionStatus statusFromNative(mln.OfflineRegionStatus status) =>
    OfflineRegionStatus(
      completedResourceCount: status.completedResourceCount,
      requiredResourceCount: status.requiredResourceCount,
      completedResourceSize: status.completedResourceSize,
      isComplete: isStatusComplete(status),
      downloadProgress: downloadProgress(status),
    );

/// Throws INVALID_ARGUMENT for a negative tile count [limit].
void checkTileCountLimit(int limit) {
  if (limit < 0) {
    throw PlatformException(
      code: OfflineErrors.invalidArgument,
      message: 'limit must be >= 0 (got $limit)',
    );
  }
}

/// Throws INVALID_ARGUMENT for a negative ambient cache size in [bytes].
void checkAmbientCacheSize(int bytes) {
  if (bytes < 0) {
    throw PlatformException(
      code: OfflineErrors.invalidArgument,
      message: 'bytes must be >= 0 (got $bytes)',
    );
  }
}

/// The largest request limit Android takes: OkHttp's dispatcher holds an
/// `int`.
const _maxRequestLimit = 2147483647;

/// Throws INVALID_ARGUMENT for a request limit Android rejects: below 1 or
/// above the largest 32-bit integer. [maxRequests] is checked first.
void checkMaxConcurrentRequests(int? maxRequests, int? maxRequestsPerHost) {
  for (final (name, value) in [
    ('maxRequests', maxRequests),
    ('maxRequestsPerHost', maxRequestsPerHost),
  ]) {
    if (value == null || (value >= 1 && value <= _maxRequestLimit)) continue;
    throw PlatformException(
      code: OfflineErrors.invalidArgument,
      message: value < 1
          ? '$name must be >= 1 (got $value)'
          : '$name must be <= $_maxRequestLimit (got $value)',
    );
  }
}
