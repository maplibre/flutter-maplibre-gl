import 'dart:convert';

import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

/// The GeoJSON data of the style calls on its way to MapLibre Native.
abstract final class GeoJsonData {
  /// Why INVALID_GEOJSON rejects a number that is NaN or infinite.
  static const nonFiniteNumber =
      'A number is NaN or infinite, which JSON cannot hold.';

  /// [geojson], the data of the source [sourceId], checked and as plain
  /// JSON, with the ids `generateId` gives when [generateIds]. Throws the
  /// INVALID_GEOJSON every platform answers for data that is not GeoJSON.
  static Object? source(
    String sourceId,
    Object? geojson, {
    required bool generateIds,
  }) {
    final reason = geoJsonError(geojson);
    if (reason != null) throw invalidGeoJson(sourceId, reason);
    final plain = _plainOrNull(geojson);
    if (plain == null) throw invalidGeoJson(sourceId, nonFiniteNumber);
    return generateIds ? withGeneratedIds(plain.value) : plain.value;
  }

  /// [geojson], a feature of the source [sourceId], checked and as plain
  /// JSON. Throws the INVALID_GEOJSON every platform answers for anything but
  /// a GeoJSON Feature.
  static Object? feature(String sourceId, Object? geojson) {
    final reason = geoJsonFeatureError(geojson);
    if (reason != null) throw invalidGeoJsonFeature(sourceId, reason);
    final plain = _plainOrNull(geojson);
    if (plain == null) throw invalidGeoJsonFeature(sourceId, nonFiniteNumber);
    return plain.value;
  }

  /// [text], the JSON text of the data of the source [sourceId], decoded and
  /// checked, with the ids `generateId` gives when [generateIds]. Throws the
  /// INVALID_GEOJSON every platform answers for text that is not GeoJSON.
  static Object? text(
    String sourceId,
    String text, {
    required bool generateIds,
  }) {
    final (:data, :error) = decodeGeoJson(text);
    if (error != null) throw invalidGeoJson(sourceId, error);
    return generateIds ? withGeneratedIds(data) : data;
  }

  /// [value] as `jsonEncode` writes it, with plain lists and maps only, or
  /// null for a number that is NaN or infinite.
  static ({Object? value})? _plainOrNull(Object? value) {
    try {
      return (value: plainJson(value));
      // The error of plainJson for what JSON cannot hold.
      // ignore: avoid_catching_errors
    } on JsonUnsupportedObjectError catch (error) {
      Object? cause = error;
      while (cause is JsonUnsupportedObjectError) {
        final unsupported = cause.unsupportedObject;
        if (unsupported is num && !unsupported.isFinite) return null;
        cause = cause.cause;
      }
      rethrow;
    }
  }

  /// [value] with every object that is not a JSON value replaced by what its
  /// `toJson()` returns, as `jsonEncode` writes it. [value] itself when
  /// nothing is replaced. Throws a [JsonUnsupportedObjectError] for what
  /// `jsonEncode` cannot write, a number that is not finite included.
  static Object? plainJson(Object? value) {
    final json = jsonValueOf(value);
    if (json == null || json is bool || json is String) return json;
    if (json is num) {
      if (json.isFinite) return json;
      throw JsonUnsupportedObjectError(json);
    }
    if (json is List) {
      List<Object?>? copy;
      for (var i = 0; i < json.length; i++) {
        final item = json[i];
        final plain = plainJson(item);
        if (!identical(plain, item)) {
          (copy ??= List<Object?>.of(json))[i] = plain;
        }
      }
      return copy ?? json;
    }
    if (json is Map) {
      Map<Object?, Object?>? copy;
      for (final entry in json.entries) {
        final plain = plainJson(entry.value);
        if (!identical(plain, entry.value)) {
          (copy ??= Map<Object?, Object?>.of(json))[entry.key] = plain;
        }
      }
      return copy ?? json;
    }
    throw JsonUnsupportedObjectError(value);
  }

  /// [geojson] with the ids `generateId` gives in maplibre-gl-js: each
  /// feature of a FeatureCollection its index, over any id it had, and a lone
  /// Feature 0. MapLibre Native has no `generateId`.
  static Object? withGeneratedIds(Object? geojson) {
    if (geojson is! Map) return geojson;
    switch (geojson['type']) {
      case 'Feature':
        return {...geojson, 'id': 0};
      case 'FeatureCollection':
        final features = geojson['features'];
        if (features is! List) return geojson;
        return {
          ...geojson,
          'features': [
            for (var i = 0; i < features.length; i++)
              {...features[i] as Map, 'id': i},
          ],
        };
    }
    return geojson;
  }
}

/// The data a GeoJSON source was given through this backend, as a
/// FeatureCollection whose features can be replaced one by one, as
/// `setGeoJsonFeature` does (`FeatureCollectionText.java` on Android).
class GeoJsonFeatures {
  GeoJsonFeatures._(this._rest, this._features, this._indexById);

  /// [data], plain JSON, as a FeatureCollection: a lone Feature is wrapped in
  /// one. Null for data that is neither.
  static GeoJsonFeatures? parse(Object? data) {
    if (data is! Map) return null;
    final Map<Object?, Object?> collection;
    switch (data['type']) {
      case 'Feature':
        collection = {
          'type': 'FeatureCollection',
          'features': [data],
        };
      case 'FeatureCollection' when data['features'] is List:
        collection = data.cast<Object?, Object?>();
      default:
        return null;
    }
    final features = List<Object?>.of(collection['features']! as List);
    final indexById = <String, int>{};
    for (var i = 0; i < features.length; i++) {
      final id = idKey(features[i]);
      if (id != null) indexById.putIfAbsent(id, () => i);
    }
    return GeoJsonFeatures._(
      {...collection}..remove('features'),
      features,
      indexById,
    );
  }

  final Map<Object?, Object?> _rest;
  final List<Object?> _features;
  final Map<String, int> _indexById;

  /// The id of [feature] as text, as Android compares ids: `2` and `"2"`
  /// match. Null without an id, or with one that is not a JSON primitive.
  static String? idKey(Object? feature) {
    if (feature is! Map) return null;
    return switch (feature['id']) {
      final String id => id,
      final num id => '$id',
      final bool id => '$id',
      _ => null,
    };
  }

  /// Replaces the first feature with the id of [feature]. False when no
  /// feature has that id, or [feature] has none.
  bool replace(Object? feature) {
    final id = idKey(feature);
    final index = id == null ? null : _indexById[id];
    if (index == null) return false;
    _features[index] = feature;
    return true;
  }

  /// The FeatureCollection, as plain JSON.
  Map<Object?, Object?> toJson() => {..._rest, 'features': _features};
}
