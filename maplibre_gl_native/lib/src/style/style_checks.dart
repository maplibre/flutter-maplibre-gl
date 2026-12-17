import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:maplibre_gl_native/src/style/geojson_data.dart';
import 'package:maplibre_gl_native/src/style/layer_property_names.dart';
import 'package:maplibre_gl_native/src/style/style_errors.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// The checks and conversions of the style calls that need no map, so they
/// run in unit tests. Each follows the Android backend of maplibre_gl.
abstract final class StyleChecks {
  /// The `type` of a source's style JSON when it is one of the style-spec
  /// types that the calls check, or null for any other, such as a source
  /// type that a registry adds.
  static String? sourceTypeName(Object? type) => switch (type) {
    'geojson' ||
    'vector' ||
    'raster' ||
    'raster-dem' ||
    'image' => type! as String,
    _ => null,
  };

  /// Whether a layer of [layerType] can draw a source of [sourceType]: the
  /// engine draws nothing for any other pair.
  static bool canDraw(String layerType, String sourceType) =>
      switch (layerType) {
        'fill' ||
        'line' ||
        'symbol' ||
        'circle' ||
        'heatmap' ||
        'fill-extrusion' => sourceType == 'geojson' || sourceType == 'vector',
        'raster' => sourceType == 'raster' || sourceType == 'image',
        'hillshade' || 'color-relief' => sourceType == 'raster-dem',
        _ => true,
      };

  /// Whether a layer of [layerType] takes a filter.
  static bool isFilterable(String layerType) => const {
    'circle',
    'fill-extrusion',
    'fill',
    'heatmap',
    'line',
    'symbol',
  }.contains(layerType);

  /// The names of [properties] that a layer of [layerType] takes, in name
  /// order, the order the Android backend checks them in. Null for a layer
  /// type it cannot change.
  static List<String>? knownProperties(
    String layerType,
    Map<String, dynamic> properties,
  ) {
    final names = layerPropertyNames[layerType];
    if (names == null) return null;
    return properties.keys.where(names.contains).toList()..sort();
  }

  /// Why [value] of [property] is not a color, or null. Only a hex color is
  /// checked: MapLibre Native reads one with digits that are not hex, such as
  /// `#ggg`, as black, where iOS and web reject it.
  static String? hexColorError(String property, Object? value) {
    if (!property.endsWith('-color') || value is! String) return null;
    final color = value.replaceAll(' ', '');
    if (!color.startsWith('#')) return null;
    final digits = color.length - 1;
    final valid =
        (digits == 3 || digits == 4 || digits == 6 || digits == 8) &&
        RegExp(r'^#[0-9a-fA-F]+$').hasMatch(color);
    return valid ? null : "Could not parse color from value '$value'.";
  }

  /// The first of [names], in their order, whose value in [properties] is
  /// rejected before it reaches MapLibre: a hex color MapLibre Native would
  /// misread, or a value JSON cannot hold. Its index in [names] and the
  /// reason, or null. A null value resets the property and always passes.
  static ({int index, String reason})? localPropertyError(
    List<String> names,
    Map<String, dynamic> properties,
  ) {
    for (var i = 0; i < names.length; i++) {
      final value = properties[names[i]];
      if (value == null) continue;
      final reason = hexColorError(names[i], value) ?? plainValueError(value);
      if (reason != null) return (index: i, reason: reason);
    }
    return null;
  }

  /// Why [value] cannot reach MapLibre as JSON, or null when it can.
  static String? plainValueError(Object? value) {
    try {
      GeoJsonData.plainJson(value);
      return null;
      // The error of plainJson, for a value JSON cannot hold.
      // ignore: avoid_catching_errors
    } on JsonUnsupportedObjectError catch (error) {
      final unsupported = error.unsupportedObject;
      return unsupported is num
          ? GeoJsonData.nonFiniteNumber
          : 'A ${unsupported.runtimeType} is not a JSON value.';
    }
  }

  /// The reason in [diagnostic], what MapLibre answered for a rejected value
  /// of [property], without the property name it may start with.
  static String propertyReason(String diagnostic, String property) {
    var reason = diagnostic.trim();
    if (reason.startsWith(property)) {
      reason = reason.substring(property.length).trim();
    }
    return reason.isEmpty ? 'MapLibre rejected the value.' : reason;
  }

  /// Why [filter] cannot be a layer filter, or null when it can: an
  /// expression array, which starts with the name of its operator, or a
  /// boolean. Null is no filter.
  static String? filterError(Object? filter) {
    final json = jsonValueOf(filter);
    if (json == null || json is bool) return null;
    if (json is List) {
      return json.isNotEmpty && json.first is String
          ? null
          : 'An expression starts with the name of its operator.';
    }
    return 'A filter is an expression array or a boolean.';
  }

  /// The INVALID_ARGUMENT of a zoom range MapLibre would take but iOS and web
  /// reject, or null for a valid one.
  static PlatformException? zoomRangeError(double minzoom, double maxzoom) {
    if (minzoom >= 0 && maxzoom <= 24 && minzoom <= maxzoom) return null;
    return StyleErrors.invalidArgument(
      'Invalid zoom range [$minzoom, $maxzoom]: both must be within 0 and 24, '
      'with minzoom not above maxzoom.',
    );
  }

  /// The INVALID_ARGUMENT for a value of `light` MapLibre Native cannot take,
  /// or null. It takes constants only, not expressions.
  static PlatformException? lightError(Map<String, dynamic> light) {
    const constantsOnly =
        ' MapLibre Native takes constant light values only, not expressions.';
    final anchor = light['anchor'];
    if (anchor != null && anchor is! String) {
      return StyleErrors.invalidArgument(
        "Invalid 'anchor' in 'light'.$constantsOnly",
      );
    }
    final position = light['position'];
    if (position != null &&
        (position is! List ||
            position.length != 3 ||
            !position.every((value) => value is num))) {
      return StyleErrors.invalidArgument(
        "Invalid 'position' in 'light'. Expected three numbers, [radial, "
        'azimuthal, polar].$constantsOnly',
      );
    }
    final color = light['color'];
    if (color != null && color is! String) {
      return StyleErrors.invalidArgument(
        "Invalid 'color' in 'light'.$constantsOnly",
      );
    }
    final intensity = light['intensity'];
    if (intensity != null && intensity is! num) {
      return StyleErrors.invalidArgument(
        "Invalid 'intensity' in 'light'.$constantsOnly",
      );
    }
    return null;
  }

  /// [current], the style's `light`, with the members [update] sets. Android
  /// sets each member on its own, so the others stay as they are.
  static Map<String, Object?> mergeLight(
    Object? current,
    Map<String, dynamic> update,
  ) => {
    if (current is Map) ...current.cast<String, Object?>(),
    for (final key in const ['anchor', 'position', 'color', 'intensity'])
      if (update[key] != null) key: update[key],
  };

  /// [value] of the global state property [name] as plain JSON, or the
  /// INVALID_ARGUMENT every platform answers for what JSON cannot carry, a
  /// `toJson()` object included.
  static Object? globalStateValue(String name, Object? value) {
    try {
      return jsonDecode(
        jsonEncode(
          value,
          toEncodable: (object) => throw JsonUnsupportedObjectError(object),
        ),
      );
      // The error of jsonEncode, for a value it cannot write.
      // ignore: avoid_catching_errors
    } on JsonUnsupportedObjectError {
      throw StyleErrors.invalidArgument(
        "The value of global state property '$name' is not valid JSON: it "
        'holds a non-finite number, or a value of a type JSON cannot carry.',
      );
    }
  }

  /// The source types the Android backend builds.
  static const _sourceTypes = {
    'vector',
    'raster',
    'raster-dem',
    'image',
    'geojson',
  };

  /// [properties], the normalized JSON of the source [sourceId], as the
  /// source JSON MapLibre Native takes, with the members the Android backend
  /// reads (`SourcePropertyConverter.java`) and none other. Throws its errors:
  /// UNSUPPORTED_SOURCE_TYPE for a type MapLibre Native has no source for,
  /// and INVALID_ARGUMENT for properties no source can be built from.
  ///
  /// The data of a GeoJSON source that is not a url comes back as it is: the
  /// caller checks it.
  static Map<String, Object?> sourceJson(
    String sourceId,
    Map<String, dynamic> properties,
  ) {
    final type = properties['type'];
    if (type is! String) {
      throw StyleErrors.unsupportedSourceType(
        "Source '$sourceId' has no type.",
      );
    }
    if (type == 'video') {
      throw StyleErrors.unsupportedSourceType(
        "Source '$sourceId' is a video source. Video sources are only "
        'supported on web.',
      );
    }
    if (!_sourceTypes.contains(type)) {
      throw StyleErrors.unsupportedSourceType(
        "Source '$sourceId' has the type '$type', which this platform does "
        'not support.',
      );
    }
    final Map<String, Object?>? json;
    try {
      json = switch (type) {
        'vector' => _vector(properties),
        'raster' => _raster(properties),
        'raster-dem' => _rasterDem(properties),
        'image' => _image(properties),
        _ => _geoJson(properties),
      };
      if (json != null && properties['volatile'] != null) {
        json['volatile'] = _bool(properties['volatile']);
      }
    } on _Unbuildable {
      throw StyleErrors.unbuildableSource(sourceId, type);
    }
    if (json == null) throw StyleErrors.unbuildableSource(sourceId, type);
    return json;
  }

  static String? _url(Map<String, dynamic> properties) {
    final url = properties['url'];
    return url is String && url.isNotEmpty ? url : null;
  }

  static Map<String, Object?>? _vector(Map<String, dynamic> properties) {
    final url = _url(properties);
    if (url != null) return {'type': 'vector', 'url': url};
    final tiles = _tileSet(properties);
    return tiles == null ? null : {'type': 'vector', ...tiles};
  }

  static Map<String, Object?>? _raster(Map<String, dynamic> properties) {
    final tileSize = properties['tileSize'];
    final size = tileSize == null ? null : _int(tileSize);
    final url = _url(properties);
    final Map<String, Object?>? base;
    if (url != null) {
      base = {'type': 'raster', 'url': url};
    } else {
      final tiles = _tileSet(properties);
      base = tiles == null ? null : {'type': 'raster', ...tiles};
    }
    if (base == null) return null;
    return {...base, 'tileSize': ?size};
  }

  static Map<String, Object?>? _rasterDem(Map<String, dynamic> properties) {
    final url = _url(properties);
    if (url != null) return {'type': 'raster-dem', 'url': url};
    final tiles = _tileSet(properties);
    if (tiles == null) return null;
    final encoding = properties['encoding'];
    return {
      'type': 'raster-dem',
      ...tiles,
      if (encoding != null) 'encoding': _string(encoding),
    };
  }

  static Map<String, Object?>? _image(Map<String, dynamic> properties) {
    if (!isImageSource(properties)) return null;
    return {
      'type': 'image',
      'url': properties['url'],
      'coordinates': [
        for (final corner in properties['coordinates'] as List)
          [
            for (final value in corner as List) (value as num).toDouble(),
          ],
      ],
    };
  }

  static Map<String, Object?>? _geoJson(Map<String, dynamic> properties) {
    final data = properties['data'];
    if (data == null) return null;
    if (data is String && data.isEmpty) return null;
    final json = <String, Object?>{'type': 'geojson', 'data': data};
    for (final key in const [
      'buffer',
      'clusterMaxZoom',
      'clusterRadius',
      'clusterMinPoints',
      'maxzoom',
    ]) {
      if (properties[key] != null) json[key] = _int(properties[key]);
    }
    for (final key in const ['cluster', 'lineMetrics']) {
      if (properties[key] != null) json[key] = _bool(properties[key]);
    }
    if (properties['tolerance'] != null) {
      json['tolerance'] = _number(properties['tolerance']);
    }
    final clusterProperties = jsonValueOf(properties['clusterProperties']);
    if (clusterProperties is Map) {
      json['clusterProperties'] = {
        for (final MapEntry(:key, :value) in clusterProperties.entries)
          if (jsonValueOf(value) case final List<Object?> list
              when list.length >= 2)
            '$key': list,
      };
    }
    return json;
  }

  /// The tiles of [properties] with the members a tile set takes, or null
  /// without tiles. Throws [_Unbuildable] for bounds or a zoom range MapLibre
  /// rejects.
  static Map<String, Object?>? _tileSet(Map<String, dynamic> properties) {
    final tiles = jsonValueOf(properties['tiles']);
    if (tiles == null) return null;
    if (tiles is! List || !tiles.every((tile) => tile is String)) {
      throw const _Unbuildable();
    }
    final json = <String, Object?>{'tiles': List<String>.from(tiles)};
    final bounds = properties['bounds'];
    if (bounds != null) json['bounds'] = _tileBounds(bounds);
    final scheme = properties['scheme'];
    if (scheme != null) json['scheme'] = _string(scheme);
    final minzoom = _tileZoom(properties['minzoom']);
    final maxzoom = _tileZoom(properties['maxzoom']);
    if (minzoom != null && maxzoom != null && minzoom > maxzoom) {
      throw const _Unbuildable();
    }
    if (minzoom != null) json['minzoom'] = minzoom;
    if (maxzoom != null) json['maxzoom'] = maxzoom;
    final attribution = properties['attribution'];
    if (attribution != null) json['attribution'] = _string(attribution);
    return json;
  }

  /// [west, south, east, north] with the latitudes clamped to the poles, as
  /// MapLibre clamps them.
  static List<double> _tileBounds(Object? bounds) {
    final values = jsonValueOf(bounds);
    if (values is! List ||
        values.length != 4 ||
        !values.every((value) => value is num && value.isFinite)) {
      throw const _Unbuildable();
    }
    final [west, south, east, north] = [
      for (final value in values) (value as num).toDouble(),
    ];
    final clampedSouth = south.clamp(-90.0, 90.0);
    final clampedNorth = north.clamp(-90.0, 90.0);
    if (clampedSouth > clampedNorth || west > east) {
      throw const _Unbuildable();
    }
    return [west, clampedSouth, east, clampedNorth];
  }

  static double? _tileZoom(Object? zoom) {
    if (zoom == null) return null;
    if (zoom is! num || !(zoom >= 0) || zoom > 255) {
      throw const _Unbuildable();
    }
    return zoom.toDouble();
  }

  static int _int(Object? value) => value is num && value.isFinite
      ? value.toInt()
      : throw const _Unbuildable();

  static double _number(Object? value) =>
      value is num ? value.toDouble() : throw const _Unbuildable();

  static bool _bool(Object? value) =>
      value is bool ? value : throw const _Unbuildable();

  static String _string(Object? value) =>
      value is String ? value : throw const _Unbuildable();

  /// Whether [properties] give an image source a url and four [lng, lat]
  /// corners, with finite longitudes and latitudes within the poles.
  static bool isImageSource(Map<String, dynamic> properties) {
    final url = properties['url'];
    if (url is! String || url.isEmpty) return false;
    final coordinates = jsonValueOf(properties['coordinates']);
    if (coordinates is! List || coordinates.length != 4) return false;
    for (final corner in coordinates) {
      final pair = jsonValueOf(corner);
      if (pair is! List || pair.length != 2) return false;
      final [longitude, latitude] = pair;
      if (longitude is! num || latitude is! num) return false;
      if (!longitude.isFinite || !(latitude >= -90 && latitude <= 90)) {
        return false;
      }
    }
    return true;
  }

  /// The four corners of [quad], clockwise from the top left, as the C API
  /// takes them, or the INVALID_ARGUMENT of a corner that is NaN or infinite.
  static List<mln.LatLng> corners(LatLngQuad quad) {
    final corners = [
      quad.topLeft,
      quad.topRight,
      quad.bottomRight,
      quad.bottomLeft,
    ];
    if (!corners.every((c) => c.latitude.isFinite && c.longitude.isFinite)) {
      throw StyleErrors.invalidArgument(StyleErrors.nonFiniteCoordinates);
    }
    return [
      for (final corner in corners)
        mln.LatLng(latitude: corner.latitude, longitude: corner.longitude),
    ];
  }

  /// The answer of `getLayerProperties` for [layer], the style-spec JSON of
  /// the layer as MapLibre Native writes it, in the shape the Android backend
  /// answers: `id`, `type`, `source` and `source-layer` when set, `minzoom`
  /// above 0 and `maxzoom` below 24, `filter` when there is one, and `paint`
  /// and `layout` with the properties Android reads. `layout` always has
  /// `visibility`.
  ///
  /// [filter] is the filter as it was set through this backend, which wins
  /// over the one MapLibre writes back; [hasFilter] tells whether there is
  /// one. A layer of a type Android does not know comes back as it is.
  static Map<String, dynamic> layerProperties(
    Map<String, Object?> layer, {
    required bool hasFilter,
    Object? filter,
  }) {
    final type = layer['type'];
    final names = layerPropertyNames[type];
    if (names == null) return shapeStyleProperties(layer);
    final json = <String, Object?>{'id': layer['id'], 'type': type};
    for (final key in const ['source', 'source-layer']) {
      if (layer[key] case final String value when value.isNotEmpty) {
        json[key] = value;
      }
    }
    if (layer['minzoom'] case final num minzoom when minzoom > 0) {
      json['minzoom'] = minzoom;
    }
    if (layer['maxzoom'] case final num maxzoom when maxzoom < 24) {
      json['maxzoom'] = maxzoom;
    }
    if (isFilterable('$type')) {
      final value = hasFilter ? filter : layer['filter'];
      // The always-true filter is the one of a layer without filter.
      if (value != null && value != true) json['filter'] = value;
    }
    Map<String, Object?> known(Object? properties) => {
      if (properties is Map)
        for (final MapEntry(:key, :value) in properties.entries)
          if (names.contains(key) && value != null) '$key': value,
    };
    final layout = known(layer['layout']);
    layout['visibility'] ??= 'visible';
    json['paint'] = known(layer['paint']);
    json['layout'] = layout;
    return shapeStyleProperties(json);
  }
}

/// Thrown where the Android backend fails to build a source.
class _Unbuildable implements Exception {
  const _Unbuildable();
}

/// The style JSON of the source [sourceId] of [map], or null when the style
/// has no such source.
Future<Map<String, Object?>?> styleSourceJson(
  mln.MapHandle map,
  String sourceId,
) async => switch (await map.getStyleSourceJson(sourceId)) {
  final Map<String, Object?> json => json,
  _ => null,
};
