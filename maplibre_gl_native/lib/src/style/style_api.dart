import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:maplibre_gl_native/src/map_host.dart';
import 'package:maplibre_gl_native/src/style/call_order.dart';
import 'package:maplibre_gl_native/src/style/geojson_data.dart';
import 'package:maplibre_gl_native/src/style/style_checks.dart';
import 'package:maplibre_gl_native/src/style/style_errors.dart';
import 'package:maplibre_gl_native/src/style/style_images.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// Sources, layers, their properties and filters, and the style's root
/// properties, on the FFI engine.
///
/// Every call answers what the Android backend answers, with the same error
/// codes and messages. Calls that name the same source or layer run in call
/// order (see [CallOrder]).
mixin FfiStyleApi on MapLibrePlatform implements FfiMapHost {
  final _order = CallOrder();

  /// The filter of each layer as this backend set it, null for none. A
  /// filter reads back as it was written, not as MapLibre rewrote it.
  final Map<String, Object?> _layerFilters = {};

  /// The data each GeoJSON source was given through this backend, plain JSON
  /// or [GeoJsonFeatures], which `setFeatureForGeoJsonSource` changes.
  final Map<String, Object?> _sourceData = {};

  /// The GeoJSON sources added with `generateId`, whose data this backend
  /// numbers: MapLibre Native has no such option.
  final Set<String> _generatedIdSources = {};

  var _followsStyleLoads = false;

  /// Forgets what this backend knows about the sources and layers of the
  /// style, which a new style replaces. Runs when the map starts to load a
  /// style; the platform may also call it from `setStyle`. The platform
  /// clears [interactiveLayerIds] itself.
  void resetStyleState() {
    _layerFilters.clear();
    _sourceData.clear();
    _generatedIdSources.clear();
  }

  // Sources ------------------------------------------------------------------

  @override
  Future<void> addGeoJsonSource(
    String sourceId,
    Map<String, dynamic> geojson, {
    String? promoteId,
  }) => _run([CallOrder.source(sourceId)], () async {
    final data = GeoJsonData.source(sourceId, geojson, generateIds: false);
    final map = await _map();
    final existing = map.getStyleSourceJson(sourceId);
    await _requireLoaded(map, [existing]);
    if (await existing != null) throw StyleErrors.sourceExists(sourceId);
    await _addingSource(
      sourceId,
      map.addStyleSourceJson(sourceId, const {'type': 'geojson'}),
    );
    _forgetSource(sourceId);
    _sourceData[sourceId] = data;
    await _setData(map, sourceId, data);
  });

  @override
  Future<void> setGeoJsonSource(
    String sourceId,
    Map<String, dynamic> geojson,
  ) {
    final generateIds = _generatedIdSources.contains(sourceId);
    return _run([CallOrder.source(sourceId)], () async {
      final data = GeoJsonData.source(
        sourceId,
        geojson,
        generateIds: generateIds,
      );
      final map = await _geoJsonSource(sourceId, 'setGeoJsonSource');
      _sourceData[sourceId] = data;
      await _setData(map, sourceId, data);
    });
  }

  @override
  Future<void> setFeatureForGeoJsonSource(
    String sourceId,
    Map<String, dynamic> geojsonFeature,
  ) => _run([CallOrder.source(sourceId)], () async {
    final feature = GeoJsonData.feature(sourceId, geojsonFeature);
    final map = await _geoJsonSource(sourceId, 'setGeoJsonFeature');
    final stored = _sourceData[sourceId];
    final features = stored is GeoJsonFeatures
        ? stored
        : GeoJsonFeatures.parse(stored);
    if (features == null) return;
    _sourceData[sourceId] = features;
    // A source added some other way, or an id its data lacks, changes nothing.
    if (features.replace(feature)) {
      await _setData(map, sourceId, features.toJson());
    }
  });

  @override
  Future<bool> editGeoJsonSource(String id, String data) {
    final generateIds = _generatedIdSources.contains(id);
    return _run([CallOrder.source(id)], () async {
      final Object? geojson;
      if (data.length > _textOffloadLength) {
        final decoded = await compute(decodeGeoJson, data);
        if (decoded.error case final reason?) throw invalidGeoJson(id, reason);
        geojson = generateIds
            ? GeoJsonData.withGeneratedIds(decoded.data)
            : decoded.data;
      } else {
        geojson = GeoJsonData.text(id, data, generateIds: generateIds);
      }
      final map = await _map();
      try {
        await map.setGeoJsonSourceData(id, mln.JsonDocument.text(geojson));
      } on mln.MaplibreException catch (error) {
        // Newer data replaced this data before it was ready.
        if (error.status != mln.Status.cancelled) return false;
      }
      _sourceData[id] = geojson;
      return true;
    });
  }

  @override
  Future<bool> editGeoJsonUrl(String id, String url) async {
    final encoded = encodeUrl(url);
    // A url that cannot be one changes nothing, as on web.
    if (encoded == null) return false;
    return _run([CallOrder.source(id)], () async {
      final map = await _map();
      try {
        await map.setGeoJsonSourceData(id, mln.JsonDocument.url(encoded));
      } on mln.MaplibreException {
        return false;
      }
      // setFeatureForGeoJsonSource cannot change data it does not hold.
      _sourceData.remove(id);
      return true;
    });
  }

  @override
  Future<void> addSource(String sourceId, SourceProperties properties) async {
    _ensureDemEncodingSupported(properties);
    final json = normalizeSource(properties.toJson());
    final generateIds =
        properties is GeojsonSourceProperties &&
        (properties.generateId ?? false);
    return _run([CallOrder.source(sourceId)], () async {
      // A string is the url of the data, which MapLibre loads.
      final data = jsonValueOf(json['data']);
      final inline = properties is GeojsonSourceProperties && data != null;
      final checked = inline && data is! String
          ? GeoJsonData.source(sourceId, data, generateIds: generateIds)
          : null;
      final map = await _map();
      final existing = map.getStyleSourceJson(sourceId);
      await _requireLoaded(map, [existing]);
      if (await existing != null) throw StyleErrors.sourceExists(sourceId);
      final source = StyleChecks.sourceJson(sourceId, json);
      if (checked != null) source['data'] = checked;
      try {
        await _addingSource(
          sourceId,
          map.addStyleSourceJson(sourceId, source),
        );
      } on mln.MaplibreException catch (error) {
        if (error.status != mln.Status.invalidArgument) rethrow;
        throw StyleErrors.unbuildableSource(sourceId, '${json['type']}');
      }
      _forgetSource(sourceId);
      if (generateIds) _generatedIdSources.add(sourceId);
    });
  }

  @override
  Future<void> removeSource(String sourceId) =>
      _run([CallOrder.source(sourceId)], () async {
        final map = await _map();
        await _requireLoaded(map);
        try {
          await map.removeStyleSource(sourceId);
        } on mln.MaplibreException catch (error) {
          // MapLibre keeps a source a layer still uses, and has nothing to
          // remove for a missing one: neither is an error on Android.
          if (error.status == mln.Status.notFound ||
              error.status == mln.Status.invalidState) {
            return;
          }
          rethrow;
        }
        _forgetSource(sourceId);
      });

  @override
  Future<void> addImageSource(
    String imageSourceId,
    Uint8List bytes,
    LatLngQuad coordinates,
  ) => _run([CallOrder.source(imageSourceId)], () async {
    final map = await _map();
    final existing = map.getStyleSourceJson(imageSourceId);
    await _requireLoaded(map, [existing]);
    if (await existing != null) throw StyleErrors.sourceExists(imageSourceId);
    final corners = StyleChecks.corners(coordinates);
    final image =
        await decodeImage(bytes) ?? (throw StyleErrors.invalidImage());
    // An image source without a url, which the image fills in the same
    // frame.
    await _addingSource(
      imageSourceId,
      _together(
        map,
        () => [
          map.addStyleSourceJson(imageSourceId, {
            'type': 'image',
            'coordinates': [
              for (final corner in corners) [corner.longitude, corner.latitude],
            ],
          }),
          map.updateImageSource(
            imageSourceId,
            mln.ImageSourceOptions(image: image),
          ),
        ],
      ),
    );
    _forgetSource(imageSourceId);
  });

  @override
  Future<void> updateImageSource(
    String imageSourceId,
    Uint8List? bytes,
    LatLngQuad? coordinates,
  ) => _run([CallOrder.source(imageSourceId)], () async {
    final map = await _map();
    final info = styleSourceJson(map, imageSourceId);
    await _requireLoaded(map, [info]);
    if ((await info)?['type'] != 'image') {
      throw StyleErrors.imageSourceNotFound(imageSourceId);
    }
    final corners = coordinates == null
        ? null
        : StyleChecks.corners(coordinates);
    // Decoded first, so a call that fails changes nothing.
    final image = bytes == null
        ? null
        : await decodeImage(bytes) ?? (throw StyleErrors.invalidImage());
    if (corners == null && image == null) return;
    await map.updateImageSource(
      imageSourceId,
      mln.ImageSourceOptions(coordinates: corners, image: image),
    );
  });

  // Layers -------------------------------------------------------------------

  @override
  Future<void> addLayer(
    String imageLayerId,
    String imageSourceId,
    double? minzoom,
    double? maxzoom,
  ) => _addLayer(
    layerId: imageLayerId,
    type: 'raster',
    sourceId: imageSourceId,
    minzoom: minzoom,
    maxzoom: maxzoom,
  );

  @override
  Future<void> addLayerBelow(
    String imageLayerId,
    String imageSourceId,
    String belowLayerId,
    double? minzoom,
    double? maxzoom,
  ) => _addLayer(
    layerId: imageLayerId,
    type: 'raster',
    sourceId: imageSourceId,
    belowLayerId: belowLayerId,
    minzoom: minzoom,
    maxzoom: maxzoom,
  );

  @override
  Future<void> addSymbolLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
    dynamic filter,
    required bool enableInteraction,
  }) => _addLayer(
    layerId: layerId,
    type: 'symbol',
    sourceId: sourceId,
    sourceLayer: sourceLayer,
    belowLayerId: belowLayerId,
    minzoom: minzoom,
    maxzoom: maxzoom,
    filter: filter,
    properties: properties,
    interactive: enableInteraction,
  );

  @override
  Future<void> addLineLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
    dynamic filter,
    required bool enableInteraction,
  }) => _addLayer(
    layerId: layerId,
    type: 'line',
    sourceId: sourceId,
    sourceLayer: sourceLayer,
    belowLayerId: belowLayerId,
    minzoom: minzoom,
    maxzoom: maxzoom,
    filter: filter,
    properties: properties,
    interactive: enableInteraction,
  );

  @override
  Future<void> addCircleLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
    dynamic filter,
    required bool enableInteraction,
  }) => _addLayer(
    layerId: layerId,
    type: 'circle',
    sourceId: sourceId,
    sourceLayer: sourceLayer,
    belowLayerId: belowLayerId,
    minzoom: minzoom,
    maxzoom: maxzoom,
    filter: filter,
    properties: properties,
    interactive: enableInteraction,
  );

  @override
  Future<void> addFillLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
    dynamic filter,
    required bool enableInteraction,
  }) => _addLayer(
    layerId: layerId,
    type: 'fill',
    sourceId: sourceId,
    sourceLayer: sourceLayer,
    belowLayerId: belowLayerId,
    minzoom: minzoom,
    maxzoom: maxzoom,
    filter: filter,
    properties: properties,
    interactive: enableInteraction,
  );

  @override
  Future<void> addFillExtrusionLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
    dynamic filter,
    required bool enableInteraction,
  }) => _addLayer(
    layerId: layerId,
    type: 'fill-extrusion',
    sourceId: sourceId,
    sourceLayer: sourceLayer,
    belowLayerId: belowLayerId,
    minzoom: minzoom,
    maxzoom: maxzoom,
    filter: filter,
    properties: properties,
    interactive: enableInteraction,
  );

  /// As on Android, the source layer of a raster layer is ignored.
  @override
  Future<void> addRasterLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
  }) => _addLayer(
    layerId: layerId,
    type: 'raster',
    sourceId: sourceId,
    belowLayerId: belowLayerId,
    minzoom: minzoom,
    maxzoom: maxzoom,
    properties: properties,
  );

  /// As on Android, the source layer of a hillshade layer is ignored.
  @override
  Future<void> addHillshadeLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
  }) => _addLayer(
    layerId: layerId,
    type: 'hillshade',
    sourceId: sourceId,
    belowLayerId: belowLayerId,
    minzoom: minzoom,
    maxzoom: maxzoom,
    properties: properties,
  );

  @override
  Future<void> addColorReliefLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    double? minzoom,
    double? maxzoom,
  }) => _addLayer(
    layerId: layerId,
    type: 'color-relief',
    sourceId: sourceId,
    belowLayerId: belowLayerId,
    minzoom: minzoom,
    maxzoom: maxzoom,
    properties: properties,
  );

  @override
  Future<void> addBackgroundLayer(
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    double? minzoom,
    double? maxzoom,
  }) => _addLayer(
    layerId: layerId,
    type: 'background',
    belowLayerId: belowLayerId,
    minzoom: minzoom,
    maxzoom: maxzoom,
    properties: properties,
  );

  @override
  Future<void> addHeatmapLayer(
    String sourceId,
    String layerId,
    Map<String, dynamic> properties, {
    String? belowLayerId,
    String? sourceLayer,
    double? minzoom,
    double? maxzoom,
    dynamic filter,
  }) => _addLayer(
    layerId: layerId,
    type: 'heatmap',
    sourceId: sourceId,
    sourceLayer: sourceLayer,
    belowLayerId: belowLayerId,
    minzoom: minzoom,
    maxzoom: maxzoom,
    filter: filter,
    properties: properties,
  );

  @override
  Future<void> removeLayer(String imageLayerId) =>
      _run([CallOrder.layer(imageLayerId)], () async {
        final map = await _map();
        await _existingLayer(map, imageLayerId);
        try {
          await map.removeStyleLayer(imageLayerId);
        } on mln.MaplibreException catch (error) {
          if (error.status != mln.Status.notFound) rethrow;
          throw StyleErrors.layerNotFound(imageLayerId);
        }
        interactiveLayerIds.remove(imageLayerId);
        _layerFilters.remove(imageLayerId);
      });

  @override
  Future<void> moveLayer(String layerId, {String? belowLayerId}) => _run(
    [
      CallOrder.layer(layerId),
      if (belowLayerId != null) CallOrder.layer(belowLayerId),
    ],
    () async {
      final map = await _map();
      final layer = map.getStyleLayerJson(layerId);
      final below = belowLayerId == null
          ? null
          : map.getStyleLayerJson(belowLayerId);
      await _requireLoaded(map, [layer, ?below]);
      final [found, belowFound] = await Future.wait([
        layer,
        below ?? Future<Object?>.value(),
      ]);
      // Both layers are checked before anything moves.
      if (found == null) throw StyleErrors.layerNotFound(layerId);
      if (belowLayerId != null && belowFound == null) {
        throw StyleErrors.layerNotFound(belowLayerId);
      }
      if (layerId == belowLayerId) return;
      await map.moveStyleLayer(layerId, beforeLayerId: belowLayerId);
    },
  );

  @override
  Future<void> setLayerProperties(
    String layerId,
    Map<String, dynamic> properties,
  ) => _run([CallOrder.layer(layerId)], () async {
    final map = await _map();
    final layer = await _existingLayer(map, layerId);
    final names = StyleChecks.knownProperties(
      '${layer['type']}',
      properties,
    );
    if (names == null) throw StyleErrors.unsupportedLayerType();
    final local = StyleChecks.localPropertyError(names, properties);
    // Every value before the first local error goes to MapLibre, which
    // answers for each. A rejected call is then undone, so it changes
    // nothing, as on Android.
    final sent = local == null ? names : names.sublist(0, local.index);
    final old = {
      ...?(layer['paint'] as Map?)?.cast<String, Object?>(),
      ...?(layer['layout'] as Map?)?.cast<String, Object?>(),
    };
    await _grouped(map, () async {
      final results = await _settled([
        for (final name in sent)
          map.setStyleLayerProperty(
            layerId,
            name,
            GeoJsonData.plainJson(properties[name]),
          ),
      ]);
      PlatformException? failure;
      for (var i = 0; i < sent.length && failure == null; i++) {
        if (_rejection(results[i]) case final diagnostic?) {
          failure = StyleErrors.invalidProperty(
            layerId,
            sent[i],
            properties[sent[i]],
            StyleChecks.propertyReason(diagnostic, sent[i]),
          );
        }
      }
      if (failure == null && local != null) {
        final name = names[local.index];
        failure = StyleErrors.invalidProperty(
          layerId,
          name,
          properties[name],
          local.reason,
        );
      }
      if (failure == null) return;
      await _settled([
        for (var i = 0; i < sent.length; i++)
          if (results[i] == null)
            map.setStyleLayerProperty(layerId, sent[i], old[sent[i]]),
      ]);
      throw failure;
    });
  });

  @override
  Future<void> setFilter(String layerId, dynamic filter) =>
      _run([CallOrder.layer(layerId)], () async {
        final map = await _map();
        await _setFilter(map, layerId, filter);
      });

  @Deprecated(
    'Use setFilter instead. MapLibreMapController.setLayerFilter calls it',
  )
  @override
  Future<bool> setLayerFilter(String layerId, String filter) async {
    final Object? json;
    try {
      json = jsonDecode(filter);
    } on FormatException {
      return false;
    }
    // Any error answers false, as on Android.
    try {
      await setFilter(layerId, json);
      return true;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<dynamic> getFilter(String layerId) =>
      _run([CallOrder.layer(layerId)], () async {
        final map = await _map();
        final layer = await _existingLayer(map, layerId);
        if (!StyleChecks.isFilterable('${layer['type']}')) {
          throw StyleErrors.notFilterable(layerId);
        }
        if (_layerFilters.containsKey(layerId)) return _layerFilters[layerId];
        final filter = layer['filter'];
        // The always-true filter is the one of a layer without filter.
        return filter == true ? null : filter;
      });

  @override
  Future<void> setLayerVisibility(String layerId, bool visible) =>
      _run([CallOrder.layer(layerId)], () async {
        final map = await _map();
        await _existingLayer(map, layerId);
        await map.setStyleLayerProperty(
          layerId,
          'visibility',
          visible ? 'visible' : 'none',
        );
      });

  @override
  Future<List<String>> setLayersVisibility(
    List<String> layerIds,
    bool visible,
  ) async {
    if (layerIds.isEmpty) return [];
    final ids = layerIds.toSet().toList();
    return _run(ids.map(CallOrder.layer), () async {
      final map = await _map();
      final layers = [for (final id in ids) map.getStyleLayerJson(id)];
      await _requireLoaded(map, layers);
      final found = await Future.wait(layers);
      // Ids with no layer are skipped and returned, as on iOS and web.
      final missing = [
        for (var i = 0; i < ids.length; i++)
          if (found[i] == null) ids[i],
      ];
      await _together(
        map,
        () => [
          for (var i = 0; i < ids.length; i++)
            if (found[i] != null)
              map.setStyleLayerProperty(
                ids[i],
                'visibility',
                visible ? 'visible' : 'none',
              ),
        ],
      );
      return missing;
    });
  }

  @override
  Future<bool?> getLayerVisibility(String layerId) =>
      _run([CallOrder.layer(layerId)], () async {
        final map = await _map();
        // The listing has the visibility evaluated, so one that a global
        // state expression drives reads as it is now.
        final layers = map.listStyleLayers();
        await _requireLoaded(map, [layers]);
        for (final layer in await layers) {
          if (layer.id == layerId) {
            return layer.visibility != mln.StyleLayerVisibility.none;
          }
        }
        // Null tells the caller there is no such layer.
        return null;
      });

  @override
  Future<void> setLayerZoomRange(
    String layerId,
    double minzoom,
    double maxzoom,
  ) async {
    // MapLibre takes any range, and iOS and web reject these.
    if (StyleChecks.zoomRangeError(minzoom, maxzoom) case final error?) {
      throw error;
    }
    return _run([CallOrder.layer(layerId)], () async {
      final map = await _map();
      await _existingLayer(map, layerId);
      await _together(
        map,
        () => [
          map.setStyleLayerProperty(layerId, 'minzoom', minzoom),
          map.setStyleLayerProperty(layerId, 'maxzoom', maxzoom),
        ],
      );
    });
  }

  @override
  Future<Map<String, dynamic>?> getLayerProperties(String layerId) =>
      _run([CallOrder.layer(layerId)], () async {
        final map = await _map();
        final json = map.getStyleLayerJson(layerId);
        await _requireLoaded(map, [json]);
        final layer = await json;
        if (layer is! Map) return null;
        return StyleChecks.layerProperties(
          layer.cast<String, Object?>(),
          hasFilter: _layerFilters.containsKey(layerId),
          filter: _layerFilters[layerId],
        );
      });

  @override
  Future<Map<String, dynamic>?> getSourceProperties(
    String sourceId,
  ) => _run([CallOrder.source(sourceId)], () async {
    final map = await _map();
    final info = styleSourceJson(map, sourceId);
    final style = map.getLoadedStyleJson();
    await _requireLoaded(map, [info, style]);
    final [found as Map<String, Object?>?, loaded] = await Future.wait([
      info,
      style,
    ]);
    if (found == null) return null;
    // A source that came with the style reads as the style wrote it,
    // the only place holding all of its properties.
    final entry = switch (loaded) {
      {'sources': final Map<String, Object?> sources} =>
        sources[sourceId] as Map?,
      _ => null,
    };
    final type = StyleChecks.sourceTypeName(found['type']);
    String? text(String key) => switch (found[key]) {
      final String value when value.isNotEmpty => value,
      _ => null,
    };
    if (type == 'image') {
      // The source's JSON holds its corners as they are now.
      return shapeStyleProperties({
        'type': 'image',
        'url': ?text('url'),
        if (found['coordinates'] case final List<Object?> corners
            when corners.length == 4)
          'coordinates': [
            for (final corner in corners)
              [for (final value in corner! as List) (value as num).toDouble()],
          ]
        else if (entry?['coordinates'] case final Object coordinates)
          'coordinates': coordinates,
      });
    }
    if (entry != null) return shapeStyleProperties(entry);
    // A source added since reports its type, its url and attribution.
    if (type == null) return null;
    // A GeoJSON source's JSON holds its data only when that is a url.
    final url = type == 'geojson' ? found['data'] : found['url'];
    return shapeStyleProperties({
      'type': type,
      if (url case final String url when url.isNotEmpty)
        (type == 'geojson' ? 'data' : 'url'): url,
      'attribution': ?text('attribution'),
    });
  });

  // Style --------------------------------------------------------------------

  @override
  Future<String?> getStyle() async {
    final map = await _map();
    try {
      final style = await map.getLoadedStyleJson();
      return style == null ? null : jsonEncode(style);
    } on mln.MaplibreException {
      // A style still loading has no JSON yet.
      return null;
    }
  }

  @override
  Future<void> setSky(SkyProperties sky) async {
    throw UnsupportedError(
      'setSky is not available on Android and iOS because MapLibre Native '
      'does not implement the sky style root object yet. '
      'The sky is supported on web.',
    );
  }

  @override
  Future<void> setTerrain(TerrainProperties? terrain) async {
    throw UnsupportedError(
      'setTerrain is not available on Android and iOS because MapLibre Native '
      'does not implement 3D terrain yet. Terrain is supported on web.',
    );
  }

  @override
  Future<void> setProjection(Object type) async {
    throw UnsupportedError(
      'setProjection is not available on Android and iOS because MapLibre '
      'Native only renders the mercator projection. '
      'Projections are supported on web.',
    );
  }

  @override
  Future<void> setLight(LightProperties light) =>
      _run(const ['root light'], () async {
        final json = light.toJson();
        final map = await _map();
        final current = map.getStyleRootProperty('light');
        await _requireLoaded(map, [current]);
        // Every value is checked before any is applied.
        if (StyleChecks.lightError(json) case final error?) {
          current.ignore();
          throw error;
        }
        try {
          await map.setStyleRootProperty(
            'light',
            StyleChecks.mergeLight(await current, json),
          );
        } on mln.MaplibreException catch (error) {
          if (error.status != mln.Status.invalidArgument) rethrow;
          throw StyleErrors.invalidArgument(
            "Invalid 'light': ${error.diagnostic}",
          );
        }
      });

  @override
  Future<void> setGlobalStateProperty(String name, Object? value) async {
    // Only what JSON carries goes, as on every platform.
    final json = StyleChecks.globalStateValue(name, value);
    return _run(const [], () async {
      final map = await _map();
      await _requireLoaded(map);
      // JSON null resets the property to the default of the style's state.
      await map.setGlobalStateProperty(name, json);
    });
  }

  @override
  Future<Map<String, dynamic>> getGlobalState() => _run(const [], () async {
    final map = await _map();
    final state = map.getGlobalState();
    await _requireLoaded(map, [state]);
    return switch (await state) {
      final Map<dynamic, dynamic> map => map.cast<String, dynamic>(),
      _ => <String, dynamic>{},
    };
  });

  // Language -----------------------------------------------------------------

  /// A text field that reads a name in some language, such as `name:en`.
  static final _languageField = RegExp('name:[a-z]+');

  /// Shows the labels in [language], as Android and web do: every symbol
  /// layer whose text field reads a `name:xx` property reads
  /// `name:<language>` instead, then `name:latin`, then `name`. Other layers
  /// and a map without a style are left as they are.
  @override
  Future<void> setMapLanguage(String language) async {
    final map = await _map();
    final List<mln.StyleLayerInfo> layers;
    try {
      layers = await map.listStyleLayers();
    } on mln.MaplibreException catch (error) {
      if (error.status == mln.Status.invalidState) return;
      rethrow;
    }
    for (final layer in layers) {
      if (layer.type != 'symbol') continue;
      final field = await map.getStyleLayerProperty(layer.id, 'text-field');
      if (field == null || !_languageField.hasMatch('$field')) continue;
      await map.setStyleLayerProperty(layer.id, 'text-field', [
        'coalesce',
        ['get', 'name:$language'],
        ['get', 'name:latin'],
        ['get', 'name'],
      ]);
    }
  }

  @override
  Future<void> matchMapLanguageWithDeviceDefault() =>
      setMapLanguage(PlatformDispatcher.instance.locale.languageCode);

  // Helpers ------------------------------------------------------------------

  /// The length of JSON text above which [editGeoJsonSource] decodes it on a
  /// background isolate.
  static const _textOffloadLength = 100000;

  /// The prefix of the probe image, which no style has.
  static const _probeImageId = 'maplibre_gl_native:style-probe';

  /// Runs [body] in call order with the calls on [keys], and answers the
  /// errors MapLibre gives it as the Android backend does.
  Future<T> _run<T>(Iterable<String> keys, Future<T> Function() body) =>
      _order.run(keys, () async {
        try {
          return await body();
        } on PlatformException {
          rethrow;
        } on mln.MaplibreException catch (error) {
          if (isDisposed) throw StyleErrors.mapDisposed();
          // The commands that change the style fail so until it loads.
          if (error.status == mln.Status.invalidState) {
            throw StyleErrors.styleNotReady();
          }
          throw PlatformException(code: 'error', message: '$error');
          // A call on a released map, which only dispose releases.
          // ignore: avoid_catching_errors
        } on StateError {
          if (isDisposed) throw StyleErrors.mapDisposed();
          rethrow;
        }
      });

  /// The map, once created. Answers MAP_DISPOSED after the platform was
  /// disposed.
  Future<mln.MapHandle> _map() async {
    if (isDisposed) throw StyleErrors.mapDisposed();
    final map = await readyMap;
    if (isDisposed) throw StyleErrors.mapDisposed();
    if (!_followsStyleLoads) {
      _followsStyleLoads = true;
      // A new style starts with none of what this backend noted.
      runtimeEvents.listen((event) {
        if (event.type == mln.RuntimeEventType.mapLoadingStarted) {
          resetStyleState();
        }
      });
    }
    return map;
  }

  /// Whether the map's style is loaded. MapLibre has no call that answers
  /// it, so this removes an image no style has: a loaded style answers that
  /// it has no such image, and a style that is not loaded refuses the change.
  /// Commands and queries run in call order, so a query made right after
  /// this sees the same style.
  static Future<bool> _styleLoaded(mln.MapHandle map) async {
    try {
      await map.removeStyleImage(_probeImageId);
      return true;
    } on mln.MaplibreException catch (error) {
      if (error.status == mln.Status.notFound) return true;
      if (error.status == mln.Status.invalidState) return false;
      rethrow;
    }
  }

  /// Answers STYLE_NOT_READY unless the style is loaded. [pending] are the
  /// queries made with this check: on an error they are ignored, so none
  /// goes unhandled.
  Future<void> _requireLoaded(
    mln.MapHandle map, [
    List<Future<Object?>> pending = const [],
  ]) async {
    final bool loaded;
    try {
      loaded = await _styleLoaded(map);
    } on Object {
      for (final future in pending) {
        future.ignore();
      }
      rethrow;
    }
    if (!loaded || styleRejected) {
      for (final future in pending) {
        future.ignore();
      }
      throw StyleErrors.styleNotReady();
    }
  }

  /// The style-spec JSON of the layer [layerId], after STYLE_NOT_READY
  /// without a style and LAYER_NOT_FOUND_ERROR without the layer.
  Future<Map<String, Object?>> _existingLayer(
    mln.MapHandle map,
    String layerId,
  ) async {
    final json = map.getStyleLayerJson(layerId);
    await _requireLoaded(map, [json]);
    return switch (await json) {
      final Map<dynamic, dynamic> layer => layer.cast<String, Object?>(),
      _ => throw StyleErrors.layerNotFound(layerId),
    };
  }

  /// The map, after STYLE_NOT_READY without a style, SOURCE_NOT_FOUND
  /// without the source [sourceId] and UNSUPPORTED_SOURCE_TYPE for a source
  /// that is not GeoJSON, which [methodName] does not apply to.
  Future<mln.MapHandle> _geoJsonSource(
    String sourceId,
    String methodName,
  ) async {
    final map = await _map();
    final info = styleSourceJson(map, sourceId);
    await _requireLoaded(map, [info]);
    final source = await info;
    if (source == null) throw StyleErrors.sourceNotFound(sourceId);
    if (source['type'] != 'geojson') {
      throw StyleErrors.notGeoJsonSource(sourceId, methodName);
    }
    return map;
  }

  /// Awaits [command], which adds the source [sourceId], and answers
  /// SOURCE_ALREADY_EXISTS when the id is taken.
  Future<void> _addingSource(String sourceId, Future<Object?> command) async {
    try {
      await command;
    } on mln.MaplibreException catch (error) {
      if (error.status != mln.Status.alreadyExists) rethrow;
      throw StyleErrors.sourceExists(sourceId);
    }
  }

  /// Sets [data] to the GeoJSON source [sourceId]. As on Android, data
  /// MapLibre fails to read is logged, not answered: it was checked before.
  Future<void> _setData(
    mln.MapHandle map,
    String sourceId,
    Object? data,
  ) async {
    try {
      await map.setGeoJsonSourceData(sourceId, mln.JsonDocument.text(data));
    } on mln.MaplibreException catch (error) {
      // Newer data replaced this data before it was ready.
      if (error.status == mln.Status.cancelled) return;
      if (error.status == mln.Status.invalidState) rethrow;
      debugPrint(
        "maplibre_gl_native: error updating source '$sourceId': $error",
      );
    }
  }

  /// Forgets what this backend knows about the source [sourceId], which was
  /// removed or replaced.
  void _forgetSource(String sourceId) {
    _sourceData.remove(sourceId);
    _generatedIdSources.remove(sourceId);
  }

  /// Adds a layer as the Android backend does. It answers, in this order:
  /// LAYER_ALREADY_EXISTS, STYLE_NOT_READY, SOURCE_NOT_FOUND,
  /// UNSUPPORTED_SOURCE_TYPE for a source the layer cannot draw,
  /// SOURCE_LAYER_REQUIRED for a vector source without [sourceLayer],
  /// INVALID_EXPRESSION for the filter, and the error of the first property
  /// in name order MapLibre rejects. A failed add leaves no layer.
  Future<void> _addLayer({
    required String layerId,
    required String type,
    String? sourceId,
    String? sourceLayer,
    String? belowLayerId,
    double? minzoom,
    double? maxzoom,
    Object? filter,
    Map<String, dynamic> properties = const {},
    bool interactive = false,
  }) => _run(CallOrder.layerAdd(sourceId, layerId, belowLayerId), () async {
    final map = await _map();
    final existing = map.getStyleLayerJson(layerId);
    final source = sourceId == null ? null : styleSourceJson(map, sourceId);
    final below = belowLayerId == null
        ? null
        : map.getStyleLayerJson(belowLayerId);
    await _requireLoaded(map, [existing, ?source, ?below]);
    final [found, sourceInfo, belowFound] = await Future.wait<Object?>([
      existing,
      source ?? Future<Object?>.value(),
      below ?? Future<Object?>.value(),
    ]);
    if (found != null) throw StyleErrors.layerExists(layerId);
    if (sourceId != null) {
      if (sourceInfo is! Map<String, Object?>) {
        throw StyleErrors.sourceNotFound(sourceId);
      }
      final sourceType = StyleChecks.sourceTypeName(sourceInfo['type']);
      if (sourceType != null && !StyleChecks.canDraw(type, sourceType)) {
        throw StyleErrors.incompatibleSource(
          layerId,
          type,
          sourceId,
          sourceType,
        );
      }
      if (sourceType == 'vector' &&
          (sourceLayer == null || sourceLayer.isEmpty)) {
        throw StyleErrors.sourceLayerRequired(layerId, sourceId);
      }
    }
    final filtered = StyleChecks.isFilterable(type);
    if (filtered && filter != null) {
      final reason =
          StyleChecks.filterError(filter) ??
          StyleChecks.plainValueError(filter);
      if (reason != null) throw StyleErrors.invalidFilter(reason);
    }
    final zooms = [?minzoom, ?maxzoom];
    if (!zooms.every((zoom) => zoom.isFinite)) {
      throw StyleErrors.unaddableLayer(
        layerId,
        'minzoom and maxzoom must be finite numbers.',
      );
    }
    final names = StyleChecks.knownProperties(type, properties) ?? const [];
    final local = StyleChecks.localPropertyError(names, properties);
    final sent = [
      for (final name in local == null ? names : names.sublist(0, local.index))
        if (properties[name] != null) name,
    ];
    final plainFilter = filtered ? GeoJsonData.plainJson(filter) : null;
    await _grouped(map, () async {
      final added = map.addStyleLayerJson({
        'id': layerId,
        'type': type,
        'source': ?sourceId,
        'source-layer': ?sourceLayer,
        'minzoom': ?minzoom,
        'maxzoom': ?maxzoom,
        // No such layer goes below, so the layer goes on top.
      }, beforeLayerId: belowFound == null ? null : belowLayerId);
      final results = await _settled([
        added,
        if (plainFilter != null)
          map.setStyleLayerProperty(layerId, 'filter', plainFilter),
        for (final name in sent)
          map.setStyleLayerProperty(
            layerId,
            name,
            GeoJsonData.plainJson(properties[name]),
          ),
      ]);
      if (results.first case final mln.MaplibreException error) {
        throw switch (error.status) {
          mln.Status.alreadyExists => StyleErrors.layerExists(layerId),
          mln.Status.notFound when sourceId != null =>
            StyleErrors.sourceNotFound(sourceId),
          mln.Status.invalidArgument => StyleErrors.unaddableLayer(
            layerId,
            error.diagnostic,
          ),
          _ => error,
        };
      }
      var next = 1;
      PlatformException? failure;
      if (plainFilter != null) {
        if (_rejection(results[next++]) case final diagnostic?) {
          failure = StyleErrors.invalidFilter(
            StyleChecks.propertyReason(diagnostic, 'filter'),
          );
        }
      }
      for (final name in sent) {
        final diagnostic = _rejection(results[next++]);
        if (failure == null && diagnostic != null) {
          failure = StyleErrors.invalidProperty(
            layerId,
            name,
            properties[name],
            StyleChecks.propertyReason(diagnostic, name),
          );
        }
      }
      if (failure == null && local != null) {
        final name = names[local.index];
        failure = StyleErrors.invalidProperty(
          layerId,
          name,
          properties[name],
          local.reason,
        );
      }
      if (failure != null) {
        await _settled([map.removeStyleLayer(layerId)]);
        throw failure;
      }
    });
    if (filtered) _layerFilters[layerId] = plainFilter;
    if (interactive) interactiveLayerIds.add(layerId);
  });

  /// Sets the filter of the layer [layerId] as the Android backend does.
  Future<void> _setFilter(
    mln.MapHandle map,
    String layerId,
    Object? filter,
  ) async {
    final layer = await _existingLayer(map, layerId);
    if (!StyleChecks.isFilterable('${layer['type']}')) {
      throw StyleErrors.notFilterable(layerId);
    }
    final reason =
        StyleChecks.filterError(filter) ?? StyleChecks.plainValueError(filter);
    if (reason != null) throw StyleErrors.invalidFilter(reason);
    final json = GeoJsonData.plainJson(filter);
    try {
      // Null removes the filter.
      await map.setStyleLayerProperty(layerId, 'filter', json);
    } on mln.MaplibreException catch (error) {
      if (error.status != mln.Status.invalidArgument) rethrow;
      throw StyleErrors.invalidFilter(
        StyleChecks.propertyReason(error.diagnostic, 'filter'),
      );
    }
    _layerFilters[layerId] = json;
  }

  /// Runs [body] in a command group, so its changes render in one frame.
  Future<T> _grouped<T>(
    mln.MapHandle map,
    Future<T> Function() body,
  ) async {
    map.discarding.beginCommandGroup();
    try {
      return await body();
    } finally {
      if (!isDisposed) map.discarding.endCommandGroup();
    }
  }

  /// Makes the commands [start] issues in one command group, and awaits
  /// them. Throws the error of the first that fails.
  Future<void> _together(
    mln.MapHandle map,
    List<Future<mln.CommandCompletion>> Function() start,
  ) async {
    final List<Future<mln.CommandCompletion>> commands;
    map.discarding.beginCommandGroup();
    try {
      commands = start();
    } finally {
      map.discarding.endCommandGroup();
    }
    await Future.wait(commands);
  }

  /// What each of [futures] completed with: null for a value, the error
  /// otherwise. Never throws.
  static Future<List<Object?>> _settled(List<Future<Object?>> futures) =>
      Future.wait([
        for (final future in futures)
          future.then<Object?>((_) => null, onError: (Object error) => error),
      ]);

  /// The diagnostic of [result] when MapLibre rejected the value, or null.
  static String? _rejection(Object? result) => switch (result) {
    null => null,
    mln.MaplibreException(
      status: mln.Status.invalidArgument,
      :final diagnostic,
    ) =>
      diagnostic,
    _ => Error.throwWithStackTrace(result, StackTrace.current),
  };

  /// The `custom` raster-dem encoding is a MapLibre GL JS feature. MapLibre
  /// Native decodes only its two built-in formulas and would read custom
  /// tiles with the default one, so this says so instead.
  static void _ensureDemEncodingSupported(SourceProperties properties) {
    if (properties is! RasterDemSourceProperties) return;
    if (properties.encoding != 'custom') return;
    throw UnsupportedError(
      'The custom raster-dem encoding is not available on Android and iOS '
      'because MapLibre Native decodes only the mapbox and terrarium '
      'encodings. Use encoding: "mapbox" or "terrarium", or serve the '
      'terrain tiles in one of those encodings. Custom encoding is '
      'supported on web. This check covers addSource() only: a raster-dem '
      'source declared inside MapLibreMap.styleString never reaches it and '
      'is decoded as mapbox without any error.',
    );
  }
}
