import 'dart:async';
import 'dart:math' show Point;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show AssetImage, ImageConfiguration;
import 'package:flutter/services.dart';
import 'package:maplibre_gl_native/src/camera_codec.dart';
import 'package:maplibre_gl_native/src/features/feature_codec.dart';
import 'package:maplibre_gl_native/src/features/feature_drag.dart';
import 'package:maplibre_gl_native/src/features/feature_hit_test.dart';
import 'package:maplibre_gl_native/src/features/image_codec.dart';
import 'package:maplibre_gl_native/src/features/polygon_hit_test.dart';
import 'package:maplibre_gl_native/src/features/snapshot.dart';
import 'package:maplibre_gl_native/src/map_host.dart';
import 'package:maplibre_gl_native/src/style/style_checks.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// Style images, feature state, feature queries, snapshots, and the taps and
/// drags on features that annotations rely on, on the FFI engine.
///
/// Calls answer, and fail, as on the Android backend: same payloads, same
/// `PlatformException` codes and messages.
mixin FfiFeatureApi on MapLibrePlatform implements FfiMapHost {
  /// The map while it renders, which feature queries read: null before the
  /// map is created and while it sleeps. The platform overrides it; with
  /// none, queries find nothing and taps only click the map.
  mln.MapHandle? get renderedMap => null;

  var _dragEnabled = true;
  var _featureTapsTriggersMapClick = false;
  var _styleLoaded = false;
  StreamSubscription<mln.RuntimeEvent>? _styleEvents;
  final _drag = FeatureDragTracker();
  final _snapshots = SnapshotCalls();

  /// Follows whether a style is loaded, as Android's `style.isFullyLoaded()`
  /// tells: from the style loaded event until a new style starts loading.
  /// Runs from the first option hook, before the map is created.
  void _watchStyle() {
    _styleEvents ??= runtimeEvents.listen((event) {
      switch (event.type) {
        case mln.RuntimeEventType.mapLoadingStarted:
          _styleLoaded = false;
        case mln.RuntimeEventType.mapStyleLoaded:
          _styleLoaded = true;
        case mln.RuntimeEventType.mapStyleImageMissing:
          if (event.payload case mln.RuntimeEventPayloadStyleImage(
            :final value,
          )) {
            unawaited(_loadAssetIcon(value.imageId));
          }
      }
    });
  }

  /// Loads an icon the style names by its Flutter asset path, as Android and
  /// iOS do. With resolution variants it is sized like `Image.asset`: the
  /// file `AssetImage` picks, at its own ratio. Without them it keeps the
  /// addImage default, one image pixel per device pixel.
  Future<void> _loadAssetIcon(String imageId) async {
    try {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      final variants = manifest.getAssetVariants(imageId);
      if (variants == null) return;
      final map = await readyMap;
      final deviceRatio = map.getSnapshot().view.extent.scaleFactor;
      final key = await AssetImage(
        imageId,
      ).obtainKey(ImageConfiguration(devicePixelRatio: deviceRatio));
      final hasVariants = variants.any(
        (variant) => variant.targetDevicePixelRatio != null,
      );
      final data = await rootBundle.load(key.name);
      final image = await decodeImage(Uint8List.sublistView(data));
      if (image == null || isDisposed) return;
      await map.setStyleImage(
        imageId,
        image,
        options: mln.StyleImageOptions(
          pixelRatio: androidImagePixelRatio(
            hasVariants ? key.scale : deviceRatio,
          ),
        ),
      );
    } on Object catch (error) {
      debugPrint(
        'maplibre_gl_native: could not load the asset icon $imageId: $error',
      );
    }
  }

  /// Whether the style is loaded and is the one the app set last.
  bool get _styleUsable => _styleLoaded && !styleRejected;

  /// Notes that the map is about to get a new style. Its loading event comes
  /// later, and a call made in between must not take the old style for it.
  void noteStyleSet() => _styleLoaded = false;

  /// The widget's `dragEnabled`, from the creation parameters.
  void configureFeatureDrag({required bool dragEnabled}) {
    _watchStyle();
    _dragEnabled = dragEnabled;
  }

  /// The feature keys of a maplibre_gl options map (at creation and on every
  /// update), such as `featureTapsTriggersMapClick`.
  void applyFeatureOptions(Map<String, dynamic> options) {
    _watchStyle();
    if (options['featureTapsTriggersMapClick'] case final bool triggers) {
      _featureTapsTriggersMapClick = triggers;
    }
  }

  // Taps and drags ------------------------------------------------------------

  /// A tap at [point]. Reports the tapped feature through
  /// [onFeatureTappedPlatform], and answers whether the map click should be
  /// reported too: always without a feature, and with one only when
  /// `featureTapsTriggersMapClick` is on.
  Future<bool> handleTap(Offset point) async {
    final hit = await _featureAt(point, draggableOnly: false);
    if (hit == null || isDisposed) return true;
    final event = pointEvent(point);
    onFeatureTappedPlatform({
      'id': featureIdText(hit.feature['id']),
      'point': event['point'],
      'latLng': event['latLng'],
      'layerId': hit.layerId,
    });
    return _featureTapsTriggersMapClick;
  }

  /// Whether dragging features is on (the widget's `dragEnabled`).
  bool get featureDragEnabled => _dragEnabled;

  /// A one-finger drag starts at [point]. Answers true when it grabbed a
  /// draggable feature, in which case the map must not pan until [dragEnd].
  /// A drag that never got its end gives way to the new one.
  Future<bool> dragStart(Offset point) async {
    if (!_dragEnabled) return false;
    final hit = await _featureAt(point, draggableOnly: true);
    if (hit == null || isDisposed) return false;
    onFeatureDraggedPlatform(
      _drag.start(featureIdText(hit.feature['id']), point, _latLngAt(point)),
    );
    return true;
  }

  /// The grabbed feature follows the finger to [point].
  void dragUpdate(Offset point) {
    if (isDisposed) return;
    if (_drag.update(point, _latLngAt) case final payload?) {
      onFeatureDraggedPlatform(payload);
    }
  }

  /// The drag ends at [point].
  void dragEnd(Offset point) {
    if (isDisposed) return;
    if (_drag.end(point, _latLngAt) case final payload?) {
      onFeatureDraggedPlatform(payload);
    }
  }

  mln.LatLng _latLngAt(Offset point) =>
      shownView().latLngAt(mln.ScreenPoint(x: point.dx, y: point.dy));

  /// The interactive feature under [point], as Android finds it, or null
  /// when there is none or the style is not loaded.
  Future<FeatureHit?> _featureAt(
    Offset point, {
    required bool draggableOnly,
  }) async {
    final interactive = interactiveLayerIds;
    if (!_styleUsable || isDisposed || interactive.isEmpty) return null;
    try {
      final map = await readyMap;
      final styleLayers = await map.listStyleLayers();
      final layers = interactiveLayersTopFirst(
        [for (final layer in styleLayers) layer.id],
        interactive,
      );
      if (layers.isEmpty || isDisposed) return null;
      final touch = _latLngAt(point);
      return await nearestFeature(
        point: point,
        layers: layers,
        query: (box, layerId) => _renderedFeatures(
          _box(box),
          _RenderedQuery(layerIds: [layerId]),
        ),
        holes: PolygonHitTest(
          touch.longitude,
          touch.latitude,
          map.getSnapshot().view.camera.zoom,
        ),
        draggableOnly: draggableOnly,
      );
    } on Exception catch (error) {
      // As on Android, a failed lookup finds nothing, and the tap still
      // clicks the map.
      debugPrint('maplibre_gl_native: feature lookup failed: $error');
      return null;
    }
  }

  // Queries -------------------------------------------------------------------

  static mln.RenderedQueryGeometry _box(Rect rect) =>
      mln.RenderedQueryGeometry.box(
        mln.ScreenBox(
          min: mln.ScreenPoint(x: rect.left, y: rect.top),
          max: mln.ScreenPoint(x: rect.right, y: rect.bottom),
        ),
      );

  /// The features the map drew in [geometry], shaped as Android answers
  /// them. Nothing while the map does not render.
  Future<List<Map<String, dynamic>>> _renderedFeatures(
    mln.RenderedQueryGeometry geometry,
    _RenderedQuery filter,
  ) async {
    final rendered = renderedMap;
    if (rendered == null) return [];
    final List<mln.RenderedFeature> features;
    try {
      features = await rendered.queryRenderedFeatures(
        geometry,
        options: mln.RenderedFeatureQueryOptions(
          // No layers queries them all, as on Android.
          layerIds: filter.layerIds.isEmpty ? null : filter.layerIds,
          filter: filter.filter,
        ),
      );
    } on mln.MaplibreException catch (error) {
      throw _filterError(error, filter.filter);
    }
    return [
      for (final found in features) ?featureFromQuery(found.feature),
    ];
  }

  /// [error] as `INVALID_EXPRESSION` when the engine rejected [filter].
  static Exception _filterError(mln.MaplibreException error, Object? filter) =>
      filter != null && error.status == mln.Status.invalidArgument
      ? FeatureErrors.invalidFilter(
          error.diagnostic.isEmpty ? '$error' : error.diagnostic,
        )
      : error;

  @override
  Future<List> queryRenderedFeatures(
    Point<double> point,
    List<String> layerIds,
    List<Object>? filter,
  ) async {
    final expression = queryFilter(filter);
    await readyMap;
    return _renderedFeatures(
      mln.RenderedQueryGeometry.point(mln.ScreenPoint(x: point.x, y: point.y)),
      _RenderedQuery(layerIds: layerIds, filter: expression),
    );
  }

  @override
  Future<List> queryRenderedFeaturesInRect(
    Rect rect,
    List<String> layerIds,
    String? filter,
  ) async {
    final expression = queryFilterText(filter);
    await readyMap;
    return _renderedFeatures(
      _box(rect),
      _RenderedQuery(layerIds: layerIds, filter: expression),
    );
  }

  @override
  Future<List> querySourceFeatures(
    String sourceId,
    String? sourceLayerId,
    List<Object>? filter,
  ) async {
    final map = await readyMap;
    _checkStyle();
    final expression = queryFilter(filter);
    final source = await styleSourceJson(map, sourceId);
    final List<String>? sourceLayers;
    switch (source?['type']) {
      case 'geojson':
        sourceLayers = null;
      case 'vector' when sourceLayerId != null:
        sourceLayers = [sourceLayerId];
      default:
        // As on Android: no source, a vector source without a source layer,
        // or a source without features finds nothing.
        return [];
    }
    final rendered = renderedMap;
    if (rendered == null) return [];
    final List<mln.SourceFeature> features;
    try {
      features = await rendered.querySourceFeatures(
        sourceId,
        options: mln.SourceFeatureQueryOptions(
          sourceLayerIds: sourceLayers,
          filter: expression,
        ),
      );
    } on mln.MaplibreException catch (error) {
      throw _filterError(error, expression);
    }
    return [
      for (final found in features) ?featureFromQuery(found.feature),
    ];
  }

  // Clusters ------------------------------------------------------------------

  /// The map to read the cluster [clusterId] of [sourceId] from, once the
  /// checks of Android passed: a loaded style, a GeoJSON source, and a
  /// cluster with that id among the loaded tiles.
  Future<mln.MapHandle> _clusterMap(
    String sourceId,
    int clusterId,
    String method,
  ) async {
    final map = await readyMap;
    _checkStyle();
    final source = await styleSourceJson(map, sourceId);
    if (source == null) throw FeatureErrors.noSource(sourceId);
    if (source['type'] != 'geojson') {
      throw FeatureErrors.notGeoJson(sourceId, method);
    }
    final rendered = renderedMap;
    if (rendered == null) throw FeatureErrors.noCluster(sourceId, clusterId);
    final clusters = await rendered.querySourceFeatures(
      sourceId,
      options: mln.SourceFeatureQueryOptions(
        filter: [
          '==',
          ['get', 'cluster_id'],
          clusterId,
        ],
      ),
    );
    if (clusters.isEmpty) throw FeatureErrors.noCluster(sourceId, clusterId);
    return rendered;
  }

  /// Runs a cluster read, answering `CLUSTER_NOT_FOUND` when the library
  /// finds no such cluster.
  static Future<T> _clusterRead<T>(
    String sourceId,
    int clusterId,
    Future<T> Function() read,
  ) async {
    try {
      return await read();
    } on mln.MaplibreException catch (error) {
      if (error.status == mln.Status.notFound ||
          error.status == mln.Status.invalidArgument) {
        throw FeatureErrors.noCluster(sourceId, clusterId);
      }
      rethrow;
    }
  }

  @override
  Future<int> getClusterExpansionZoom(String sourceId, int clusterId) async {
    final map = await _clusterMap(
      sourceId,
      clusterId,
      'getClusterExpansionZoom',
    );
    return _clusterRead(
      sourceId,
      clusterId,
      () => map.getClusterExpansionZoom(sourceId, clusterId),
    );
  }

  @override
  Future<List<Map<String, dynamic>>> getClusterChildren(
    String sourceId,
    int clusterId,
  ) async {
    final map = await _clusterMap(sourceId, clusterId, 'getClusterChildren');
    return featuresOfCollection(
      await _clusterRead(
        sourceId,
        clusterId,
        () => map.getClusterFeatures(
          sourceId,
          clusterId,
          const mln.ClusterFeatureSelection.children(),
        ),
      ),
    );
  }

  @override
  Future<List<Map<String, dynamic>>> getClusterLeaves(
    String sourceId,
    int clusterId, {
    int limit = 10,
    int offset = 0,
  }) async {
    final map = await _clusterMap(sourceId, clusterId, 'getClusterLeaves');
    return featuresOfCollection(
      await _clusterRead(
        sourceId,
        clusterId,
        () => map.getClusterFeatures(
          sourceId,
          clusterId,
          mln.ClusterFeatureSelection.leaves(
            mln.ClusterLeafPage(limit: limit, offset: offset),
          ),
        ),
      ),
    );
  }

  // Feature state -------------------------------------------------------------

  void _checkStyle() {
    if (!_styleUsable) throw FeatureErrors.styleNotLoaded();
  }

  /// The selector of a feature state call, once the checks of Android
  /// passed: a loaded style, a GeoJSON or vector source, and a source layer
  /// for a vector source.
  Future<mln.FeatureStateSelector> _stateSelector(
    mln.MapHandle map,
    String sourceId,
    String? sourceLayer, {
    String? featureId,
    String? stateKey,
  }) async {
    _checkStyle();
    final source = await styleSourceJson(map, sourceId);
    if (source == null) throw FeatureErrors.noSource(sourceId);
    final type = source['type'];
    switch (type) {
      case 'vector':
        if (sourceLayer == null) {
          throw FeatureErrors.featureStateSourceLayer(sourceId);
        }
      case 'geojson':
        break;
      default:
        throw FeatureErrors.featureStateSourceType(sourceId, type);
    }
    return mln.FeatureStateSelector(
      sourceId: sourceId,
      // A GeoJSON source has no source layers, and Android ignores one.
      sourceLayerId: type == 'vector' ? sourceLayer! : '',
      // Feature state is keyed by the id as text, as Android passes it.
      featureId: featureId == null
          ? null
          : mln.FeatureId.stringValue(featureId),
      stateKey: stateKey ?? '',
    );
  }

  @override
  Future<void> setFeatureState(
    String sourceId,
    String featureId,
    Map<String, dynamic> state, {
    String? sourceLayer,
  }) async {
    final map = await readyMap;
    final selector = await _stateSelector(
      map,
      sourceId,
      sourceLayer,
      featureId: featureId,
    );
    if (!isJsonState(state)) {
      throw FeatureErrors.invalidState(featureId, sourceId);
    }
    try {
      await map.setFeatureState(selector, state);
    } on mln.MaplibreException {
      throw FeatureErrors.setStateRejected(featureId, sourceId);
    }
  }

  @override
  Future<void> removeFeatureState(
    String sourceId, {
    String? featureId,
    String? stateKey,
    String? sourceLayer,
  }) async {
    // A key lives in one feature's state.
    if (featureId == null && stateKey != null) {
      throw FeatureErrors.stateKeyWithoutFeature();
    }
    final map = await readyMap;
    final selector = await _stateSelector(
      map,
      sourceId,
      sourceLayer,
      featureId: featureId,
      stateKey: stateKey,
    );
    try {
      await map.removeFeatureState(selector);
    } on mln.MaplibreException {
      throw FeatureErrors.removeStateRejected(sourceId);
    }
  }

  @override
  Future<Map<String, dynamic>?> getFeatureState(
    String sourceId,
    String featureId, {
    String? sourceLayer,
  }) async {
    final map = await readyMap;
    final selector = await _stateSelector(
      map,
      sourceId,
      sourceLayer,
      featureId: featureId,
    );
    // The map answers an empty state for a feature without one, where the
    // SDKs answer null.
    return switch (await map.getFeatureState(selector)) {
      final Map<dynamic, dynamic> state when state.isNotEmpty => {
        for (final MapEntry(:key, :value) in state.entries) '$key': value,
      },
      _ => null,
    };
  }

  // Images --------------------------------------------------------------------

  @override
  Future<void> addImage(
    String name,
    Uint8List bytes, [
    bool sdf = false,
    double? pixelRatio,
  ]) async {
    final map = await readyMap;
    _checkStyle();
    final image = await decodeImage(bytes);
    if (image == null) throw FeatureErrors.undecodableImage();
    final ratio = androidImagePixelRatio(
      pixelRatio ?? map.getSnapshot().view.extent.scaleFactor,
    );
    try {
      await map.setStyleImage(
        name,
        image,
        options: mln.StyleImageOptions(
          pixelRatio: ratio,
          sdf: sdf,
          // Images added through the API stay until removed, as on Android.
          keepUnused: true,
        ),
      );
    } on mln.MaplibreException catch (error) {
      if (error.status == mln.Status.invalidState) {
        throw FeatureErrors.styleNotLoaded();
      }
      throw FeatureErrors.imageRejected(error.diagnostic);
    }
  }

  // Snapshots and waits -------------------------------------------------------

  /// Renders the map's style, as it loaded, from the current camera,
  /// offscreen as Android's snapshotter does. A newer call cancels this one.
  @override
  Future<Uint8List> takeSnapshot({int? width, int? height}) async {
    // Waits for the view to have a size, as on iOS: before that the snapshot
    // would come out at the smallest extent.
    final map = await sizedMap;
    if (!_styleUsable) {
      throw PlatformException(
        code: FeatureErrors.styleNotReady,
        message: 'Map style is not loaded',
      );
    }
    return _snapshots.run((isCurrent) async {
      final url = await map.getStyleUrl();
      final style = url.isEmpty
          ? (url: null, json: await map.getLoadedStyleJson())
          : (url: url, json: null);
      final camera = (await map.getCamera()).camera;
      final view = map.getSnapshot().view.extent;
      final size = snapshotSize(width, height, view);
      if (!isCurrent()) return Uint8List(0);
      return renderSnapshot(
        style: style,
        camera: CameraCodec.options(CameraCodec.position(camera)),
        width: size.width,
        height: size.height,
        scaleFactor: view.scaleFactor,
        isCurrent: isCurrent,
      );
    });
  }

  /// Nothing to wait for, as on Android, where camera calls answer once the
  /// move is over.
  @override
  Future<void> waitUntilMapIsIdleAfterMovement() async {}

  /// Web only: nothing to wait for, as on Android.
  @override
  Future<void> waitUntilMapTilesAreLoaded() async {}

  @override
  void dispose() {
    _snapshots.cancel(
      FeatureErrors.mapDisposed,
      'The map was disposed before the snapshot was ready.',
    );
    _drag.cancel();
    unawaited(_styleEvents?.cancel());
    _styleEvents = null;
    super.dispose();
  }
}

/// The layers and filter of a rendered features query.
@immutable
final class _RenderedQuery {
  const _RenderedQuery({required this.layerIds, this.filter});

  /// The layers to query; empty queries them all.
  final List<String> layerIds;

  /// The filter expression, or null for none.
  final Object? filter;
}
