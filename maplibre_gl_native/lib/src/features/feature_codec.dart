import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// The error codes and messages of the feature calls, as the Android backend
/// answers them (see `StyleChecks.java` and `MapLibreMapController.java`).
abstract final class FeatureErrors {
  static const styleNotReady = 'STYLE_NOT_READY';
  static const sourceNotFound = 'SOURCE_NOT_FOUND';
  static const sourceLayerRequired = 'SOURCE_LAYER_REQUIRED';
  static const unsupportedSourceType = 'UNSUPPORTED_SOURCE_TYPE';
  static const invalidArgument = 'INVALID_ARGUMENT';
  static const invalidExpression = 'INVALID_EXPRESSION';
  static const invalidImage = 'INVALID_IMAGE';
  static const clusterNotFound = 'CLUSTER_NOT_FOUND';
  static const featureStateNotApplied = 'FEATURE_STATE_NOT_APPLIED';
  static const snapshotError = 'SNAPSHOT_ERROR';
  static const mapDisposed = 'MAP_DISPOSED';

  static PlatformException styleNotLoaded() => PlatformException(
    code: styleNotReady,
    message:
        'Style is null or not fully loaded. Has onStyleLoaded() already been '
        'invoked?',
  );

  static PlatformException noSource(String sourceId) => PlatformException(
    code: sourceNotFound,
    message: "Source '$sourceId' does not exist in the current style.",
  );

  static PlatformException invalidFilter(String reason) => PlatformException(
    code: invalidExpression,
    message: 'Invalid filter: $reason',
    details: reason,
  );

  static PlatformException undecodableImage() => PlatformException(
    code: invalidImage,
    message: 'Failed to decode image bytes.',
  );

  static PlatformException noCluster(String sourceId, int clusterId) =>
      PlatformException(
        code: clusterNotFound,
        message:
            "Cluster '$clusterId' is not one of the current clusters of source "
            "'$sourceId'. Cluster ids are reassigned as the data or the "
            'viewport changes, so read the id from a freshly queried feature.',
      );

  /// A cluster call on a source that is not GeoJSON. [method] is the Dart
  /// method.
  static PlatformException notGeoJson(String sourceId, String method) =>
      PlatformException(
        code: unsupportedSourceType,
        message:
            "Source '$sourceId' is not a GeoJSON source. $method only applies "
            'to clustered GeoJSON sources.',
      );

  static PlatformException featureStateSourceLayer(String sourceId) =>
      PlatformException(
        code: sourceLayerRequired,
        message:
            "Source '$sourceId' is a vector source, so feature state calls on "
            "it require a 'sourceLayer'.",
      );

  static PlatformException featureStateSourceType(
    String sourceId,
    mln.StyleSourceType type,
  ) => PlatformException(
    code: unsupportedSourceType,
    message:
        "Source '$sourceId' is a ${sourceClassName(type)}. Feature state only "
        'applies to GeoJSON and vector sources.',
  );

  static PlatformException invalidState(String featureId, String sourceId) =>
      PlatformException(
        code: invalidArgument,
        message:
            "The state for feature '$featureId' on source '$sourceId' is not "
            'valid JSON: it holds a non-finite number, or a value of a type '
            'JSON cannot carry.',
      );

  static PlatformException stateKeyWithoutFeature() => PlatformException(
    code: invalidArgument,
    message:
        "removeFeatureState with a 'stateKey' also requires the 'featureId' "
        'that owns the key.',
  );

  static PlatformException setStateRejected(
    String featureId,
    String sourceId,
  ) => PlatformException(
    code: featureStateNotApplied,
    message:
        "setFeatureState for feature '$featureId' on source '$sourceId' was "
        'rejected by the SDK. This usually means the source is no longer '
        'attached to the map.',
  );

  static PlatformException removeStateRejected(String sourceId) =>
      PlatformException(
        code: featureStateNotApplied,
        message:
            "removeFeatureState on source '$sourceId' was rejected by the SDK. "
            'This usually means the source is no longer attached to the map.',
      );

  /// The name Android gives a source of [type] in its messages: the class of
  /// the SDK's source object.
  static String sourceClassName(mln.StyleSourceType type) => switch (type) {
    mln.StyleSourceType.vector => 'VectorSource',
    mln.StyleSourceType.raster => 'RasterSource',
    mln.StyleSourceType.rasterDem => 'RasterDemSource',
    mln.StyleSourceType.geoJson => 'GeoJsonSource',
    mln.StyleSourceType.image => 'ImageSource',
    mln.StyleSourceType.video => 'VideoSource',
    mln.StyleSourceType.customGeometry => 'CustomGeometrySource',
    mln.StyleSourceType.customVector => 'CustomVectorSource',
    _ => 'Source',
  };
}

/// The property Dart adds on Android to a feature whose id is text that reads
/// as a number. The engine here keeps id types, so it only needs removing.
const stringIdMarker = 'maplibre_gl:string_id';

/// A feature id as the Android SDK hands it over: as text, with a whole
/// number written without a fraction. Null for a feature without one.
String? featureIdText(Object? id) => switch (id) {
  null => null,
  final String text => text,
  final double value when value.isFinite && value == value.truncateToDouble() =>
    value.toInt().toString(),
  _ => id.toString(),
};

/// A GeoJSON feature that a query found, in the shape the Android backend
/// answers with: `type` Feature, an `id` only when it has one (a whole number
/// as an int), and `properties` always present.
Map<String, dynamic>? featureFromQuery(Object? feature) {
  if (feature is! Map) return null;
  final result = <String, dynamic>{
    for (final MapEntry(:key, :value) in feature.entries) '$key': value,
  };
  result['type'] = 'Feature';
  switch (result['id']) {
    case null || '':
      result.remove('id');
    case final double id when id.isFinite && id == id.truncateToDouble():
      result['id'] = id.toInt();
  }
  final properties = result['properties'];
  result['properties'] = properties is Map
      ? <String, dynamic>{
          for (final MapEntry(:key, :value) in properties.entries)
            if (key != stringIdMarker) '$key': value,
        }
      : <String, dynamic>{};
  return result;
}

/// The features of a GeoJSON FeatureCollection, as [featureFromQuery] shapes
/// them. Anything else holds none.
List<Map<String, dynamic>> featuresOfCollection(Object? collection) {
  if (collection is! Map) return [];
  final features = collection['features'];
  if (features is! List) return [];
  return [
    for (final feature in features) ?featureFromQuery(feature),
  ];
}

/// The filter a query runs with, from its decoded JSON, as Android reads it:
/// an expression array is used, any other JSON value means no filter.
///
/// Throws `INVALID_EXPRESSION` for an array that does not start with the name
/// of its operator.
Object? queryFilter(Object? json) {
  if (json is! List) return null;
  if (json.isEmpty || json.first is! String) {
    throw FeatureErrors.invalidFilter(
      'An expression starts with the name of its operator.',
    );
  }
  return json;
}

/// [queryFilter] of filter text. Throws `INVALID_EXPRESSION` for text that
/// is not JSON.
Object? queryFilterText(String? text) {
  if (text == null) return null;
  final Object? json;
  try {
    json = jsonDecode(text);
  } on FormatException {
    throw FeatureErrors.invalidFilter('Not valid JSON.');
  }
  return queryFilter(json);
}

/// Whether a feature can be dragged: its `draggable` property is true, as the
/// Android SDK reads it (a boolean, or text that says true).
bool isDraggable(Map<String, dynamic> feature) {
  final properties = feature['properties'];
  if (properties is! Map) return false;
  return switch (properties['draggable']) {
    final bool value => value,
    final String text => text.toLowerCase() == 'true',
    _ => false,
  };
}

/// Whether [state] has a JSON form: no non-finite number, and only values
/// JSON can carry.
bool isJsonState(Map<String, dynamic> state) => _isJson(state);

bool _isJson(Object? value) => switch (value) {
  null || bool() || String() || int() => true,
  final double number => number.isFinite,
  final List<dynamic> list => list.every(_isJson),
  final Map<dynamic, dynamic> map =>
    map.keys.every((key) => key is String) && map.values.every(_isJson),
  _ => false,
};

/// The pixel ratio an image added with [pixelRatio] gets on Android, where
/// it travels as a bitmap density in dots per inch.
double androidImagePixelRatio(double pixelRatio) {
  final dpi = (pixelRatio * 160).round();
  return (dpi < 1 ? 1 : dpi) / 160;
}
