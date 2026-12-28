import 'dart:async';
import 'dart:convert';
import 'dart:math' show Point;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:maplibre_gl_native/src/camera_codec.dart';
import 'package:maplibre_gl_native/src/features/feature_api.dart';
import 'package:maplibre_gl_native/src/global/ffi_global_platform.dart';
import 'package:maplibre_gl_native/src/map_gestures.dart';
import 'package:maplibre_gl_native/src/map_host.dart';
import 'package:maplibre_gl_native/src/frame_pacing.dart';
import 'package:maplibre_gl_native/src/location/location_puck.dart';
import 'package:maplibre_gl_native/src/location/user_location.dart';
import 'package:maplibre_gl_native/src/map_renderer.dart';
import 'package:maplibre_gl_native/src/native_runtimes.dart';
import 'package:maplibre_gl_native/src/ornaments/ornaments.dart';
import 'package:maplibre_gl_native/src/size_gate.dart';
import 'package:maplibre_gl_native/src/style/style_api.dart';
import 'package:maplibre_gl_native/src/style/style_errors.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// The error code every platform answers for an invalid argument.
const _invalidArgument = 'INVALID_ARGUMENT';

/// The maplibre_gl platform of one map on the FFI engine.
///
/// Implemented so far: the map, its style, the camera and its events,
/// gestures and their options, taps, screen projections, and the app
/// lifecycle. Every other member throws an [UnimplementedError] through
/// [noSuchMethod].
class FfiMapPlatform extends MapLibrePlatform
    with FfiStyleApi, FfiFeatureApi
    implements FfiMapHost {
  FfiMapPlatform(this.pacing);

  final FramePacing pacing;

  /// Every live map, newest last, for the spike's benchmark page.
  static final List<FfiMapPlatform> live = [];

  MapRenderer? _renderer;
  MapRenderer? get renderer => _renderer;

  final _ready = Completer<MapRenderer>();
  var _disposed = false;

  /// Holds back the calls that need the view to have a size: a map laid out
  /// at 0x0 is created at once, as on the SDKs.
  final _sizeGate = SizeGate();

  /// The Flutter texture of the map, which changes when a sleeping map
  /// wakes on a platform that gave its texture up.
  final ValueNotifier<int?> textureId = ValueNotifier(null);

  /// Which gestures move the camera.
  final gestureFlags = GestureFlags();

  /// The camera of the frame on screen, which widgets over the map follow.
  final ValueNotifier<mln.Camera?> shownCamera = ValueNotifier(null);

  /// The ornaments over the map: their options, the camera they show, and
  /// the attributions of the style's sources.
  final ornamentConfig = OrnamentConfig();
  final ValueNotifier<OrnamentCamera> ornamentCamera = ValueNotifier(
    const OrnamentCamera(),
  );
  final ValueNotifier<List<String>> attributions = ValueNotifier(const []);

  /// The user location that the app pushes, and the puck that shows it.
  late final userLocation = UserLocationState(
    onLocation: (location) => onUserLocationUpdatedPlatform(location),
    onTrackingChanged: (mode) => onCameraTrackingChangedPlatform(mode),
    onTrackingDismissed: () => onCameraTrackingDismissedPlatform(null),
    follow: _follow,
  );

  /// The view of the frame on screen.
  mln.MapView? _shownView;

  var _trackCameraPosition = false;
  var _gestureMoving = false;
  var _cameraMoving = false;
  Timer? _idleTimer;

  /// How long the camera stays still after its last command ends before the
  /// move counts as over, so a command right after it goes on with the move.
  static const _idleDelay = Duration(milliseconds: 120);

  AppLifecycleListener? _lifecycle;

  final _events = StreamController<mln.RuntimeEvent>.broadcast(sync: true);

  @override
  Stream<mln.RuntimeEvent> get runtimeEvents => _events.stream;

  @override
  Future<void> initPlatform(int id) async {
    final renderer = await _ready.future;
    // maplibre_gl's controller listens from here on, so the events kept since
    // the map was created, a style loaded from the cache included, reach it.
    renderer.start();
    if (!_disposed) userLocation.start();
  }

  @override
  Widget buildView(
    Map<String, dynamic> creationParams,
    OnPlatformViewCreatedCallback onPlatformViewCreated,
    Set<Factory<OneSequenceGestureRecognizer>>? gestureRecognizers,
  ) => _FfiMapView(
    platform: this,
    creationParams: creationParams,
    onPlatformViewCreated: onPlatformViewCreated,
  );

  /// Creates the map at [extent]. A view without a size ([sized] false)
  /// gets the smallest extent, and the calls that need a size wait for one.
  Future<void> _create(
    mln.LogicalExtent extent,
    Map<String, dynamic> creationParams, {
    required bool sized,
  }) async {
    final options = Map<String, dynamic>.from(
      creationParams['options'] as Map? ?? const {},
    );
    _applyOptions(options);
    configureFeatureDrag(
      dragEnabled: creationParams['dragEnabled'] as bool? ?? true,
    );
    if (CameraCodec.positionFromMap(creationParams['initialCameraPosition'])
        case final position?) {
      _initialPosition = position;
      ornamentCamera.value = OrnamentCamera(
        bearing: position.bearing,
        zoom: position.zoom,
        latitude: position.target.latitude,
      );
    }
    final renderer = await MapRenderer.create(
      extent: extent,
      pacing: pacing,
      setUp: (map) async {
        if (CameraCodec.positionFromMap(
              creationParams['initialCameraPosition'],
            )
            case final camera?) {
          map.discarding.updateCamera(
            mln.CameraUpdate(camera: CameraCodec.options(camera)),
          );
        }
        _applyCameraLimits(map, options);
        final style = creationParams['styleString'] as String?;
        if (style != null) await _setStyle(map, style);
      },
    );
    if (_disposed) {
      await renderer.dispose();
      return;
    }
    renderer
      ..onEvent = _onEvent
      ..onFrame = _onFrame
      ..onTextureChanged = () => textureId.value = renderer.textureId;
    textureId.value = renderer.textureId;
    _renderer = renderer;
    _lifecycle = AppLifecycleListener(
      onHide: () => renderer.setAsleep(asleep: true),
      onShow: () => renderer.setAsleep(asleep: false),
    );
    live.add(this);
    _sizeGate.hasSize = sized;
    _ready.complete(renderer);
  }

  /// Counts the layouts, so a resize that a newer layout overtook does not
  /// give the view a size.
  var _layout = 0;

  /// Follows the size the view lays out at: null while it has none. The calls
  /// waiting for a size run once the map was resized to it.
  void _layOut(mln.LogicalExtent? extent) {
    final renderer = _renderer;
    if (_disposed || renderer == null) return;
    final layout = ++_layout;
    if (extent == null) {
      _sizeGate.hasSize = false;
      return;
    }
    void sized(Object? _) {
      if (!_disposed && layout == _layout) _sizeGate.hasSize = true;
    }

    // A failed resize is logged by the renderer; the map keeps its extent.
    unawaited(renderer.resize(extent).then(sized, onError: sized));
  }

  /// Runs [call] with the renderer once the view has a size, as the SDKs run
  /// the calls that move the camera, or once it first had one for a call
  /// that only [readsCamera]. See [SizeGate].
  Future<T> _whenSized<T>(
    Future<T> Function(MapRenderer renderer) call, {
    bool readsCamera = false,
  }) async {
    final renderer = await _ready.future;
    return _sizeGate.run(() => call(renderer), readsCamera: readsCamera);
  }

  // Options ------------------------------------------------------------------

  void _applyOptions(Map<String, dynamic> options) {
    gestureFlags.apply(options);
    applyFeatureOptions(options);
    ornamentConfig.applyOptions(options);
    userLocation.applyOptions(options);
    if (options['trackCameraPosition'] case final bool track) {
      _trackCameraPosition = track;
    }
  }

  /// Applies `cameraTargetBounds` and `minMaxZoomPreference`, when the
  /// options carry them. Bounds count as a camera change for MapLibre Native,
  /// so they are only sent when asked for.
  static void _applyCameraLimits(
    mln.MapHandle map,
    Map<String, dynamic> options,
  ) {
    final hasBounds = options.containsKey('cameraTargetBounds');
    final hasZoom = options.containsKey('minMaxZoomPreference');
    if (!hasBounds && !hasZoom) return;
    mln.LatLngBounds? bounds;
    var unbounded = false;
    if (options['cameraTargetBounds'] case final List<dynamic> target) {
      // CameraTargetBounds.toJson() is [bounds or null]; null is unbounded,
      // which also lets the map cross the antimeridian.
      final entry = target.isEmpty ? null : target.first;
      if (entry case [final List<dynamic> sw, final List<dynamic> ne]) {
        bounds = mln.LatLngBounds(
          southwest: CameraCodec.latLng(_latLng(sw)),
          northeast: CameraCodec.latLng(_latLng(ne)),
        );
      } else {
        unbounded = true;
      }
    }
    double? minZoom;
    double? maxZoom;
    if (options['minMaxZoomPreference'] case [final min, final max]) {
      minZoom = (min as num?)?.toDouble() ?? 0;
      maxZoom = (max as num?)?.toDouble() ?? 25.5;
    }
    map.discarding.setOptions(
      mln.MapOptions(
        bounds: bounds,
        unbounded: unbounded,
        minZoom: minZoom,
        maxZoom: maxZoom,
      ),
    );
  }

  static LatLng _latLng(List<dynamic> json) =>
      LatLng((json[0] as num).toDouble(), (json[1] as num).toDouble());

  @override
  Future<CameraPosition?> updateMapOptions(
    Map<String, dynamic> optionsUpdate,
  ) async {
    _applyOptions(optionsUpdate);
    await _ready.future;
    // Only the options that move the camera wait for a size, so the others
    // keep their place among the calls made after them, as on iOS.
    if (optionsUpdate.containsKey('cameraTargetBounds') ||
        optionsUpdate.containsKey('minMaxZoomPreference')) {
      await _whenSized(
        (renderer) async => _applyCameraLimits(renderer.map, optionsUpdate),
      );
    }
    // A rebuilt widget with a new styleString loads it, as on Android, iOS
    // and web.
    if (optionsUpdate['styleString'] case final String style) {
      await setStyle(style);
    }
    return _trackedPosition();
  }

  /// The map's camera, for the controller's `cameraPosition`. Null without
  /// `trackCameraPosition`, as Android and iOS answer it.
  CameraPosition? _trackedPosition() {
    final camera = _mapCamera ?? shownCamera.value;
    if (!_trackCameraPosition || camera == null) return null;
    return CameraCodec.position(camera);
  }

  // Style --------------------------------------------------------------------

  @override
  bool get styleRejected => _styleRejected;
  var _styleRejected = false;

  /// Hands [style], a URL or a style JSON, to the map. Notes JSON that the
  /// map refuses in [styleRejected].
  Future<void> _setStyle(mln.MapHandle map, String style) async {
    _styleRejected = false;
    noteStyleSet();
    final trimmed = style.trimLeft();
    if (!trimmed.startsWith('{')) {
      map.discarding.setStyle(mln.JsonDocument.url(style));
      return;
    }
    try {
      await map.setStyle(mln.JsonDocument.text(jsonDecode(trimmed)));
    } on FormatException {
      _styleRejected = true;
    } on mln.MaplibreException catch (error) {
      if (error.status != mln.Status.invalidArgument) rethrow;
      _styleRejected = true;
    }
  }

  @override
  Future<void> setStyle(String styleString) async {
    final renderer = await _ready.future;
    // A new style drops every layer, the interactive ones too, and the
    // filters and GeoJSON data the style mixin keeps for it.
    interactiveLayerIds.clear();
    resetStyleState();
    await _setStyle(renderer.map, styleString);
  }

  @override
  Future<List<dynamic>> getLayerIds() async {
    final renderer = await _ready.future;
    _checkStyleKept();
    final layers = await renderer.map.listStyleLayers();
    return [for (final layer in layers) layer.id];
  }

  @override
  Future<List<dynamic>> getSourceIds() async {
    final renderer = await _ready.future;
    _checkStyleKept();
    final sources = await renderer.map.listStyleSources();
    return [if (sources case final Map<String, Object?> byId) ...byId.keys];
  }

  /// Answers STYLE_NOT_READY after a style the map refused: the layers and
  /// sources it still has belong to the old style, which the SDKs drop.
  void _checkStyleKept() {
    if (_styleRejected) throw StyleErrors.styleNotReady();
  }

  // Events -------------------------------------------------------------------

  void _onEvent(mln.RuntimeEvent event) {
    if (!_disposed) _events.add(event);
    switch (event.type) {
      case mln.RuntimeEventType.mapStyleLoaded:
        unawaited(_loadAttributions());
        // Android checks the location permission again with each style.
        userLocation.retry();
        onMapStyleLoadedPlatform(null);
      case mln.RuntimeEventType.mapSourceChanged:
        unawaited(_loadAttributions());
      case mln.RuntimeEventType.mapIdle:
        onMapIdlePlatform(null);
      case mln.RuntimeEventType.mapCameraWillChange ||
          mln.RuntimeEventType.mapCameraIsChanging ||
          mln.RuntimeEventType.mapCameraDidChange:
        _onCameraEvent(event);
      case mln.RuntimeEventType.mapLoadingFailed:
        debugPrint('maplibre_gl_native: loading failed: ${event.message}');
      // Logged as MapLibre Android logs them: a style can't show its labels
      // without glyphs, or its icons without a sprite.
      case mln.RuntimeEventType.mapGlyphsError ||
          mln.RuntimeEventType.mapSpriteError ||
          mln.RuntimeEventType.mapRenderError:
        debugPrint('maplibre_gl_native: ${event.type}: ${event.message}');
    }
  }

  Future<void> _loadAttributions() async {
    final renderer = _renderer;
    if (renderer == null || _disposed) return;
    final sources = await renderer.map.listStyleSources();
    if (_disposed) return;
    final list = [
      if (sources case final Map<String, Object?> byId)
        for (final source in byId.values)
          if (source case {
            'attribution': final String attribution,
          } when attribution.isNotEmpty)
            attribution,
    ];
    if (!listEquals(list, attributions.value)) attributions.value = list;
  }

  /// Turns the map back to north, as a tap on the compass does on Android.
  void _onCompassTap() => unawaited(
    _updateCamera(
      CameraUpdate.bearingTo(0),
      mln.CameraUpdateMode.ease,
      duration: const Duration(milliseconds: 150),
    ),
  );

  /// Keeps the camera of the frame on screen, which the ornaments, the puck
  /// and the taps follow.
  void _onFrame(mln.RenderFrameResult frame) {
    if (_disposed) return;
    _shownView = frame.view;
    final camera = frame.view.camera;
    if (camera == shownCamera.value) return;
    // The camera moves from the one the map first showed.
    if (_mapCamera == null) {
      _mapCamera = camera;
      // A camera command before the first frame, as tracking an early user
      // location, moved the camera while its events didn't count yet. The
      // map may hold it already when this frame doesn't show it yet.
      final latest = _renderer?.map.getSnapshot();
      if (latest != null &&
          _initialPosition != null &&
          !_samePosition(
            CameraCodec.position(latest.view.camera),
            _initialPosition!,
          )) {
        _mapCamera = latest.view.camera;
        _mapCameraGeneration = latest.generation;
        _cameraMoved(latest.view.camera);
      }
    }
    shownCamera.value = camera;
    ornamentCamera.value = OrnamentCamera(
      bearing: camera.bearing,
      zoom: camera.zoom,
      latitude: camera.center.latitude,
    );
  }

  /// The map's camera as of its last camera event, ahead of the frame on
  /// screen; null before the first frame.
  mln.Camera? _mapCamera;

  /// The `initialCameraPosition` of the map, which the controller starts
  /// from.
  CameraPosition? _initialPosition;

  static bool _samePosition(CameraPosition a, CameraPosition b) {
    bool near(double x, double y) => (x - y).abs() < 1e-9;
    return near(a.target.latitude, b.target.latitude) &&
        near(a.target.longitude, b.target.longitude) &&
        near(a.zoom, b.zoom) &&
        near(a.bearing, b.bearing) &&
        near(a.tilt, b.tilt);
  }

  /// The map state generation that [_mapCamera] comes from.
  var _mapCameraGeneration = 0;

  /// Camera commands that began and haven't ended yet. A command that cuts
  /// another short ends it and begins at once, so the count stays up.
  var _openCameraChanges = 0;

  /// Follows the camera through the map's camera events, as the SDKs do: a
  /// move starts with the first change and ends once every camera command
  /// has ended and no gesture holds the camera. The events come as the map
  /// moves the camera, before a frame draws it, so the callbacks don't wait
  /// for the screen.
  void _onCameraEvent(mln.RuntimeEvent event) {
    final renderer = _renderer;
    if (_disposed || renderer == null) return;
    final command = switch (event.payload) {
      mln.RuntimeEventPayloadCameraChange(:final value) =>
        value.source == mln.CameraChangeSource.command,
      _ => true,
    };
    final ended = event.type == mln.RuntimeEventType.mapCameraDidChange;
    if (command) {
      if (event.type == mln.RuntimeEventType.mapCameraWillChange) {
        _openCameraChanges++;
        _idleTimer?.cancel();
      } else if (ended && _openCameraChanges > 0) {
        _openCameraChanges--;
      }
    }
    // Before the first frame the map is still setting up its camera.
    if (_mapCamera == null) return;
    final snapshot = renderer.map.getSnapshot();
    if (snapshot.generation >= event.generation) {
      _onMapCamera(snapshot.view.camera, snapshot.generation);
      if (ended) _armIdleIfStill();
      return;
    }
    // The snapshot doesn't hold the change yet, so ask the map, which answers
    // once its pending commands apply.
    unawaited(
      renderer.map.getCamera().then((result) {
        if (_disposed) return;
        _onMapCamera(result.camera, result.generation);
        if (ended) _armIdleIfStill();
      }),
    );
  }

  void _onMapCamera(mln.Camera camera, int generation) {
    if (generation < _mapCameraGeneration) return;
    _mapCameraGeneration = generation;
    if (camera == _mapCamera) return;
    _mapCamera = camera;
    _cameraMoved(camera);
  }

  /// Reports a new [camera]: the move starts, if it hasn't yet, and goes on.
  void _cameraMoved(mln.Camera camera) {
    if (!_cameraMoving) {
      _cameraMoving = true;
      onCameraMoveStartedPlatform(
        _gestureMoving
            ? CameraMoveReason.gesture
            : CameraMoveReason.programmatic,
      );
    }
    if (_trackCameraPosition) {
      onCameraMovePlatform(CameraCodec.position(camera));
    }
    // A change that no command or gesture began, as a resize, ends once the
    // camera stays still.
    if (_openCameraChanges == 0 && !_gestureMoving) _armIdle();
  }

  void _armIdleIfStill() {
    if (_cameraMoving && _openCameraChanges == 0 && !_gestureMoving) {
      _armIdle();
    }
  }

  /// Ends the move after [_idleDelay], unless the camera moves again.
  void _armIdle() {
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleDelay, () {
      if (_disposed || !_cameraMoving || _gestureMoving) return;
      if (_openCameraChanges > 0) return;
      _cameraMoving = false;
      onCameraIdlePlatform(_trackedPosition());
    });
  }

  void _onGestureStart() {
    _gestureMoving = true;
    userLocation.onGesture();
  }

  void _onGestureEnd() {
    _gestureMoving = false;
    _armIdleIfStill();
  }

  void _onTap(Offset point) => unawaited(() async {
    if (await handleTap(point) && !_disposed) {
      onMapClickPlatform(pointEvent(point));
    }
  }());

  void _onLongPress(Offset point) => onMapLongClickPlatform(pointEvent(point));

  // FfiMapHost ---------------------------------------------------------------

  @override
  Future<mln.MapHandle> get readyMap async => (await _ready.future).map;

  @override
  Future<mln.MapHandle> get sizedMap =>
      _whenSized((renderer) async => renderer.map, readsCamera: true);

  /// The view of the frame on screen, or the map's latest view before the
  /// first frame: what a tap or the puck lands on.
  @override
  ViewConverter shownView() {
    final renderer = _renderer;
    if (renderer == null) {
      throw StateError('maplibre_gl_native: the map is not created yet.');
    }
    return ViewConverter(renderer.map, _shownView);
  }

  @override
  ({double width, double height}) get viewSize {
    final extent = _renderer?.extent;
    return (
      width: extent?.width.toDouble() ?? 0,
      height: extent?.height.toDouble() ?? 0,
    );
  }

  @override
  bool get isDisposed => _disposed;

  @override
  final Set<String> interactiveLayerIds = {};

  @override
  mln.MapHandle? get renderedMap => _renderer?.renderedMap;

  @override
  Map<String, dynamic> pointEvent(Offset point) => {
    'point': Point<double>(point.dx, point.dy),
    'latLng': CameraCodec.fromLatLng(
      shownView().latLngAt(mln.ScreenPoint(x: point.dx, y: point.dy)),
    ),
  };

  // Camera -------------------------------------------------------------------

  /// The map's current view, which a camera call shows as soon as it
  /// completes, before a frame draws it, as the SDKs answer.
  ViewConverter _currentView() {
    final renderer = _renderer;
    if (renderer == null) {
      throw StateError('maplibre_gl_native: the map is not created yet.');
    }
    return ViewConverter(renderer.map);
  }

  Future<mln.CameraOptions> _target(
    MapRenderer renderer,
    CameraUpdate update,
  ) {
    final extent = renderer.extent;
    // Read once, and only by the updates relative to the camera.
    Future<mln.Camera>? current;
    Future<mln.Camera> camera() =>
        current ??= renderer.map.getCamera().then((query) => query.camera);
    return CameraCodec.target(
      update,
      current: camera,
      viewCenter: mln.ScreenPoint(x: extent.width / 2, y: extent.height / 2),
      fitBounds: (bounds, padding) async =>
          _fitBounds(renderer, await camera(), bounds, padding),
      latLngAt: (point) => _currentView().latLngAt(point),
    );
  }

  /// The camera that shows [bounds] in the area that [padding] and the
  /// content insets leave, as on Android and iOS. The padding lasts for this
  /// move only: the camera keeps its center in the middle of the insets'
  /// area.
  Future<mln.CameraOptions> _fitBounds(
    MapRenderer renderer,
    mln.Camera current,
    mln.LatLngBounds bounds,
    mln.EdgeInsets padding,
  ) async {
    final view = renderer.map.getSnapshot().view;
    final insets = view.viewport.padding;
    final width = view.extent.width - insets.left - insets.right;
    final height = view.extent.height - insets.top - insets.bottom;
    // The middle of the frame that the padding leaves, as a fraction of the
    // insets' area. A frame with no room fails the fit.
    final focus = mln.Focus(
      x: width > 0
          ? (padding.left + (width - padding.left - padding.right) / 2) / width
          : 0.5,
      y: height > 0
          ? (padding.top + (height - padding.top - padding.bottom) / 2) / height
          : 0.5,
    );
    final fitted = await renderer.map.cameraForArea(
      mln.CameraFitArea.bounds(bounds),
      fitOptions: mln.CameraFitOptions(
        margin: padding,
        focus: focus,
        bearing: current.bearing,
        pitch: current.pitch,
      ),
    );
    // The fitted camera draws the bounds' middle at the frame's middle. The
    // same picture with the center in the middle of the insets' area has
    // there the location drawn at that point.
    final fittedView = view.copyWith(
      camera: view.camera.copyWith(
        center: fitted.center,
        focus: focus,
        zoom: fitted.zoom,
        bearing: current.bearing,
        pitch: current.pitch,
      ),
    );
    final center = ViewConverter(renderer.map, fittedView).latLngAt(
      mln.ScreenPoint(
        x: insets.left + width / 2,
        y: insets.top + height / 2,
      ),
    );
    return mln.CameraOptions(
      center: center,
      focus: _middle,
      zoom: fitted.zoom,
      bearing: current.bearing,
      pitch: current.pitch,
    );
  }

  /// The camera's focus: its center in the middle of the insets' area.
  static const _middle = mln.Focus(x: 0.5, y: 0.5);

  /// Moves the camera, and answers true once it arrives or false when
  /// another move cuts it short, as the Android and iOS SDKs do.
  Future<bool> _updateCamera(
    CameraUpdate update,
    mln.CameraUpdateMode mode, {
    Duration? duration,
    CameraAnimationInterpolation? interpolation,
  }) async {
    final move = await _startCamera(
      update,
      mode,
      duration: duration,
      interpolation: interpolation,
    );
    return move.ended;
  }

  /// Starts moving the camera, and answers once the move started. Fails with
  /// `INVALID_ARGUMENT` for a value the map cannot take, as the other
  /// platforms do.
  Future<({Future<bool> ended})> _startCamera(
    CameraUpdate update,
    mln.CameraUpdateMode mode, {
    Duration? duration,
    CameraAnimationInterpolation? interpolation,
  }) async {
    if (CameraCodec.updateError(update) case final message?) {
      throw PlatformException(code: _invalidArgument, message: message);
    }
    try {
      return await _whenSized(
        (renderer) => _moveCamera(
          renderer,
          update,
          mode,
          duration: duration,
          interpolation: interpolation,
        ),
      );
    } on mln.MaplibreException catch (error) {
      if (error.status != mln.Status.invalidArgument) rethrow;
      throw PlatformException(
        code: _invalidArgument,
        message: error.diagnostic,
      );
    }
  }

  Future<({Future<bool> ended})> _moveCamera(
    MapRenderer renderer,
    CameraUpdate update,
    mln.CameraUpdateMode mode, {
    Duration? duration,
    CameraAnimationInterpolation? interpolation,
  }) async {
    var camera = await _target(renderer, update);
    if (camera.center case final center?) {
      // The engine keeps the copy of the world a center is in. The SDKs move
      // to the copy nearest the camera, so a move takes the shortest way.
      final from = renderer.map.getSnapshot().view.camera.center.longitude;
      camera = camera.copyWith(
        center: center.copyWith(
          longitude: CameraCodec.nearestLongitude(center.longitude, from),
        ),
      );
    }
    if (mode == mln.CameraUpdateMode.jump) {
      await renderer.map.updateCamera(mln.CameraUpdate(camera: camera));
      return (ended: Future.value(true));
    }
    final ended = Completer<bool>();
    await renderer.map.updateCamera(
      mln.CameraUpdate(
        mode: mode,
        camera: camera,
        animation: mln.AnimationOptions(
          durationMs: duration?.inMilliseconds.toDouble(),
          easing: CameraCodec.easing(interpolation),
          endHandler: mln.CameraTransitionHandler(
            callback: (end) {
              if (!ended.isCompleted) {
                ended.complete(
                  end.outcome == mln.CameraTransitionOutcome.completed,
                );
              }
            },
          ),
        ),
      ),
    );
    return (ended: ended.future);
  }

  @override
  Future<bool?> moveCamera(CameraUpdate cameraUpdate) =>
      _updateCamera(cameraUpdate, mln.CameraUpdateMode.jump);

  /// A flight, as `MapLibreMap.animateCamera` is on Android. Without a
  /// duration it lasts 300 ms, as on Android and iOS, where MapLibre Native
  /// would work one out from the distance.
  @override
  Future<bool?> animateCamera(
    CameraUpdate cameraUpdate, {
    Duration? duration,
  }) => _updateCamera(
    cameraUpdate,
    mln.CameraUpdateMode.fly,
    duration: duration ?? _defaultAnimation,
  );

  static const _defaultAnimation = Duration(milliseconds: 300);

  @override
  Future<bool> easeCamera(
    CameraUpdate cameraUpdate, {
    Duration? duration,
    CameraAnimationInterpolation? interpolation,
  }) => _updateCamera(
    cameraUpdate,
    mln.CameraUpdateMode.ease,
    duration: duration,
    interpolation: interpolation,
  );

  @override
  Future<CameraPosition?> queryCameraPosition() async {
    final renderer = await _whenSized(
      (renderer) async => renderer,
      readsCamera: true,
    );
    return CameraCodec.position((await renderer.map.getCamera()).camera);
  }

  @override
  Future<LatLngBounds> getVisibleRegion() async {
    final renderer = await _whenSized(
      (renderer) async => renderer,
      readsCamera: true,
    );
    final width = renderer.extent.width.toDouble();
    final height = renderer.extent.height.toDouble();
    // The corners keep the copy of the world they are in, so a view across
    // the antimeridian spans from west to east without wrapping. LatLng then
    // wraps each edge, and the east edge can read smaller than the west one,
    // as on Android, iOS and web.
    final corners = _currentView().latLngsAt([
      const mln.ScreenPoint(),
      mln.ScreenPoint(x: width),
      mln.ScreenPoint(y: height),
      mln.ScreenPoint(x: width, y: height),
    ], wrapped: false);
    double min(Iterable<double> v) => v.reduce((a, b) => a < b ? a : b);
    double max(Iterable<double> v) => v.reduce((a, b) => a > b ? a : b);
    final lats = corners.map((c) => c.latitude);
    var west = min(corners.map((c) => c.longitude));
    var east = max(corners.map((c) => c.longitude));
    if (east - west >= 360) {
      // The view shows the whole world: report it from -180 to 180.
      final lngs = corners.map((c) => CameraCodec.wrapLongitude(c.longitude));
      west = min(lngs);
      east = max(lngs);
    }
    return LatLngBounds(
      southwest: LatLng(min(lats), west),
      northeast: LatLng(max(lats), east),
    );
  }

  /// Eases the camera to show the bounds, and answers once the move started,
  /// as on Android, iOS and web.
  @override
  Future<void> setCameraBounds({
    required double west,
    required double north,
    required double south,
    required double east,
    required int padding,
  }) async {
    if (![west, north, south, east].every((v) => v.isFinite)) {
      throw PlatformException(
        code: _invalidArgument,
        message: CameraCodec.nonFiniteCoordinates,
      );
    }
    if (north.abs() > 90 || south.abs() > 90) {
      throw PlatformException(
        code: _invalidArgument,
        message: 'Latitude must be within -90 and 90.',
      );
    }
    if (padding < -0x80000000 || padding > 0x7FFFFFFF) {
      throw PlatformException(
        code: _invalidArgument,
        message: 'Padding $padding does not fit in 32 bits.',
      );
    }
    final p = padding.toDouble();
    await _startCamera(
      CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: LatLng(south, west),
          northeast: LatLng(north, east),
        ),
        left: p,
        top: p,
        right: p,
        bottom: p,
      ),
      mln.CameraUpdateMode.ease,
      duration: const Duration(milliseconds: 200),
    );
  }

  @override
  Future<Point<num>> toScreenLocation(LatLng latLng) async =>
      (await toScreenLocationBatch([latLng])).single;

  @override
  Future<List<Point<num>>> toScreenLocationBatch(
    Iterable<LatLng> latLngs,
  ) async {
    await _whenSized((renderer) async => renderer, readsCamera: true);
    final list = latLngs.toList();
    if (!list.every((l) => l.latitude.isFinite && l.longitude.isFinite)) {
      throw PlatformException(
        code: _invalidArgument,
        message: CameraCodec.nonFiniteCoordinates,
      );
    }
    final points = _currentView().pointsOf([
      for (final l in list) CameraCodec.latLng(l),
    ]);
    return [for (final p in points) Point<num>(p.x, p.y)];
  }

  @override
  Future<LatLng> toLatLng(Point<num> screenLocation) async {
    await _whenSized((renderer) async => renderer, readsCamera: true);
    final x = screenLocation.x.toDouble();
    final y = screenLocation.y.toDouble();
    if (!x.isFinite || !y.isFinite) {
      throw PlatformException(
        code: _invalidArgument,
        message: 'Screen coordinates must be finite numbers.',
      );
    }
    return CameraCodec.fromLatLng(
      _currentView().latLngAt(mln.ScreenPoint(x: x, y: y)),
    );
  }

  @override
  Future<double> getMetersPerPixelAtLatitude(double latitude) async {
    await _whenSized((renderer) async => renderer, readsCamera: true);
    return _currentView().metersPerPixelAtLatitude(latitude);
  }

  // User location ------------------------------------------------------------

  /// Moves the camera to the user location for a tracking [mode], as the
  /// Android location component does: to its position, and in GPS and
  /// compass modes to its bearing too, the only heading the engine has. Over a [glide] it moves at constant speed, in step
  /// with the puck, so the puck stays where the camera holds it.
  void _follow(
    UserLocation location,
    MyLocationTrackingMode mode,
    Duration? glide,
  ) {
    final bearing = switch (mode) {
      MyLocationTrackingMode.trackingGps ||
      MyLocationTrackingMode.trackingCompass => userLocation.bearingOf(
        location,
        forCamera: true,
      ),
      _ => null,
    };
    unawaited(
      _whenSized(
        (renderer) => renderer.map.updateCamera(
          mln.CameraUpdate(
            mode: mln.CameraUpdateMode.ease,
            camera: mln.CameraOptions(
              // The copy of the world nearest the camera, so the camera
              // doesn't go round the world at the antimeridian.
              center: mln.LatLng(
                latitude: location.position.latitude,
                longitude: CameraCodec.nearestLongitude(
                  location.position.longitude,
                  renderer.map.getSnapshot().view.camera.center.longitude,
                ),
              ),
              bearing: bearing,
            ),
            animation: glide == null
                ? const mln.AnimationOptions(durationMs: 750)
                : mln.AnimationOptions(
                    durationMs: glide.inMilliseconds.toDouble(),
                    easing: CameraCodec.easing(
                      CameraAnimationInterpolation.linear,
                    ),
                  ),
          ),
        ),
      ).then<void>((_) {}, onError: (Object _) {}),
    );
  }

  @override
  Future<void> setManualLocation(ManualLocationUpdate update) async =>
      userLocation.setManual(update);

  @override
  Future<LatLng?> requestMyLocationLatLng() async {
    try {
      return await userLocation.lastLatLng();
    } on PlatformException {
      // As with the SDK engine, a failed lookup reads as no known location.
      return null;
    }
  }

  @override
  Future<void> updateMyLocationTrackingMode(
    MyLocationTrackingMode myLocationTrackingMode,
  ) async => userLocation.setTrackingMode(myLocationTrackingMode);

  /// Tilts the camera while it tracks the user location, at constant speed
  /// as on Android and iOS. Answers false when another move cuts it short.
  @override
  Future<bool> setTrackingCameraOptions({
    required double tilt,
    Duration? duration,
  }) async {
    if (!userLocation.enabled) {
      throw PlatformException(
        code: 'LOCATION_COMPONENT_NOT_READY',
        message:
            'The location component is not ready. Ensure the map was created '
            'with myLocationEnabled: true.',
      );
    }
    if (userLocation.trackingMode == MyLocationTrackingMode.none) {
      throw PlatformException(
        code: 'TRACKING_NOT_ACTIVE',
        message:
            'A tracking mode other than MyLocationTrackingMode.none must be '
            'active before a tracking camera option can be applied.',
      );
    }
    return _updateCamera(
      CameraUpdate.tiltTo(tilt),
      mln.CameraUpdateMode.ease,
      duration: duration ?? const Duration(milliseconds: 1250),
      interpolation: CameraAnimationInterpolation.linear,
    );
  }

  // Rendering and settings ---------------------------------------------------

  /// Stops rendering; the map keeps its last frame on screen.
  @override
  Future<void> pauseMap() async {
    userLocation.paused = true;
    (await _ready.future).paused = true;
  }

  @override
  Future<void> resumeMap() async {
    userLocation.paused = false;
    (await _ready.future).paused = false;
  }

  @override
  Future<void> setMaximumFps(int fps) async {
    (await _ready.future).maximumFps = fps;
  }

  /// MapLibre has no telemetry, as on Android: it always reads back off.
  @override
  Future<void> setTelemetryEnabled(bool enabled) async {}

  @override
  Future<bool> getTelemetryEnabled() async => false;

  /// Takes the network back after `setOffline(true)`, as Android does: the
  /// network counts as reachable until `setOffline` changes it again.
  @override
  Future<void> forceOnlineMode() async =>
      mln.setNetworkMode(mln.NetworkMode.online);

  /// Sets headers for the requests whose URL matches [filter], for every map
  /// in the app, as the SDKs do.
  @override
  Future<void> setCustomHeaders(
    Map<String, String> headers,
    List<String> filter,
  ) => NativeRuntimes.setCustomHeaders(headers, filter);

  /// The headers of the last [setCustomHeaders], without the global ones.
  @override
  Future<Map<String, String>> getCustomHeaders() async =>
      Map.of(NativeRuntimes.customHeaders);

  /// Makes the ambient cache stale, for every map, as the SDKs do: maps check
  /// each resource with the server when they next use it.
  @override
  Future<void> invalidateAmbientCache() =>
      (MapLibreGlobalPlatform.instance as FfiGlobalPlatform)
          .invalidateAmbientCache();

  /// Empties the ambient cache, for every map, as the top-level
  /// `clearAmbientCache` does.
  @override
  Future<void> clearAmbientCache() =>
      MapLibreGlobalPlatform.instance.clearAmbientCache();

  /// Sets the map padding that moves the map's center, as the SDKs do.
  @override
  Future<void> updateContentInsets(EdgeInsets insets, bool animated) {
    final padding = mln.EdgeInsets(
      top: insets.top,
      left: insets.left,
      bottom: insets.bottom,
      right: insets.right,
    );
    return _whenSized((renderer) async {
      final map = renderer.map;
      // New insets stop the move under way, as on Android and iOS. The map's
      // padding alone would let it go on.
      await map.cancelCameraTransitions();
      if (!animated) {
        await map.setOptions(mln.MapOptions(padding: padding));
        return;
      }
      // The padding applies at once. Keeping the picture in place, then
      // easing back to the center, slides the map as the SDKs animate it.
      final center = map.getSnapshot().view.camera.center;
      await map.setOptions(
        mln.MapOptions(padding: padding, paddingKeep: mln.PaddingKeep.picture),
      );
      await map.updateCamera(
        mln.CameraUpdate(
          mode: mln.CameraUpdateMode.ease,
          camera: mln.CameraOptions(center: center),
        ),
      );
    });
  }

  // Lifecycle ----------------------------------------------------------------

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    live.remove(this);
    _sizeGate.close();
    // A map disposed while it was being created fails the calls waiting
    // for it.
    if (!_ready.isCompleted) {
      _ready.future.ignore();
      _ready.completeError(StyleErrors.mapDisposed());
    }
    _idleTimer?.cancel();
    _lifecycle?.dispose();
    unawaited(_events.close());
    shownCamera.dispose();
    gestureFlags.dispose();
    userLocation.dispose();
    textureId.dispose();
    ornamentCamera.dispose();
    attributions.dispose();
    ornamentConfig.dispose();
    unawaited(_renderer?.dispose());
    _renderer = null;
    super.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError(
    'maplibre_gl_native: ${invocation.memberName} is not implemented yet.',
  );
}

class _FfiMapView extends StatefulWidget {
  const _FfiMapView({
    required this.platform,
    required this.creationParams,
    required this.onPlatformViewCreated,
  });

  final FfiMapPlatform platform;
  final Map<String, dynamic> creationParams;
  final OnPlatformViewCreatedCallback onPlatformViewCreated;

  @override
  State<_FfiMapView> createState() => _FfiMapViewState();
}

class _FfiMapViewState extends State<_FfiMapView> {
  static var _nextId = 0;
  var _creating = false;

  mln.LogicalExtent _extent(Size size) => mln.LogicalExtent(
    width: size.width.round().clamp(1, 16384),
    height: size.height.round().clamp(1, 16384),
    scaleFactor: MediaQuery.devicePixelRatioOf(context),
  );

  /// Creates the map on the first layout, even at 0x0, as the SDKs do, and
  /// follows the size of the later ones.
  void _onLayout(Size size) {
    if (_creating) {
      widget.platform._layOut(size.isEmpty ? null : _extent(size));
      return;
    }
    _creating = true;
    final id = _nextId++;
    unawaited(
      widget.platform
          ._create(
            _extent(size),
            widget.creationParams,
            sized: !size.isEmpty,
          )
          .then((_) {
            if (!mounted) return;
            setState(() {});
            widget.onPlatformViewCreated(id);
          })
          .catchError((Object error, StackTrace stack) {
            FlutterError.reportError(
              FlutterErrorDetails(
                exception: error,
                stack: stack,
                library: 'maplibre_gl_native',
              ),
            );
          }),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      if (!size.isFinite) return const SizedBox.expand();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onLayout(size);
      });
      final platform = widget.platform;
      final renderer = platform.renderer;
      if (renderer == null || size.isEmpty) return const SizedBox.expand();
      return Stack(
        fit: StackFit.expand,
        children: [
          MapGestures(
            recognizer: () => GestureSink.native(renderer.map),
            flags: platform.gestureFlags,
            onTap: platform._onTap,
            onLongPress: platform._onLongPress,
            onGestureStart: platform._onGestureStart,
            onGestureEnd: platform._onGestureEnd,
            featureDrag: FeatureDragHooks(
              enabled: () => platform.featureDragEnabled,
              start: platform.dragStart,
              update: platform.dragUpdate,
              end: platform.dragEnd,
            ),
            child: ValueListenableBuilder(
              valueListenable: platform.textureId,
              builder: (context, id, _) =>
                  Texture(textureId: id ?? renderer.textureId),
            ),
          ),
          LocationPuck(
            state: platform.userLocation,
            camera: platform.shownCamera,
            view: platform.shownView,
          ),
          ValueListenableBuilder(
            valueListenable: platform.attributions,
            builder: (context, attributions, _) => OrnamentsOverlay(
              config: platform.ornamentConfig,
              camera: platform.ornamentCamera,
              attributions: attributions,
              onCompassTap: platform._onCompassTap,
            ),
          ),
        ],
      );
    },
  );
}
