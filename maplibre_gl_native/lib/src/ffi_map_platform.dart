import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:maplibre_gl_native/src/map_gestures.dart';
import 'package:maplibre_gl_native/src/map_renderer.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// The maplibre_gl platform of one map on the FFI engine.
///
/// Spike: the map renders, follows gestures, loads its style and takes the
/// common camera updates. Every member not written yet throws an
/// [UnimplementedError] through [noSuchMethod].
class FfiMapPlatform extends MapLibrePlatform {
  FfiMapPlatform(this.pacing);

  final FramePacing pacing;

  /// Every live map, newest last, for the spike's benchmark page.
  static final List<FfiMapPlatform> live = [];

  MapRenderer? _renderer;
  MapRenderer? get renderer => _renderer;

  final _ready = Completer<MapRenderer>();
  var _disposed = false;

  @override
  Future<void> initPlatform(int id) async {
    await _ready.future;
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

  Future<void> _create(
    mln.LogicalExtent extent,
    Map<String, dynamic> creationParams,
  ) async {
    final renderer = await MapRenderer.create(
      extent: extent,
      pacing: pacing,
      setUp: (map) async {
        if (_positionFromMap(creationParams['initialCameraPosition'])
            case final camera?) {
          map.discarding.updateCamera(
            mln.CameraUpdate(camera: _cameraOptions(camera)),
          );
        }
        final style = creationParams['styleString'] as String?;
        if (style != null) _setStyle(map, style);
      },
    );
    if (_disposed) {
      await renderer.dispose();
      return;
    }
    renderer.onEvent = _onEvent;
    _renderer = renderer;
    live.add(this);
    _ready.complete(renderer);
  }

  static void _setStyle(mln.MapHandle map, String style) {
    final trimmed = style.trimLeft();
    if (trimmed.startsWith('{')) {
      map.discarding.setStyleJson(jsonDecode(trimmed));
    } else {
      map.discarding.setStyleUrl(style);
    }
  }

  void _onEvent(mln.RuntimeEvent event) {
    switch (event.type) {
      case mln.RuntimeEventType.mapStyleLoaded:
        onMapStyleLoadedPlatform(null);
      case mln.RuntimeEventType.mapIdle:
        onMapIdlePlatform(null);
      case mln.RuntimeEventType.mapCameraDidChange:
        unawaited(_reportCamera());
      case mln.RuntimeEventType.mapLoadingFailed:
        debugPrint('maplibre_gl_native: loading failed: ${event.message}');
    }
  }

  Future<void> _reportCamera() async {
    final renderer = _renderer;
    if (renderer == null || _disposed) return;
    final result = await renderer.map.getCamera();
    if (_disposed) return;
    onCameraIdlePlatform(_cameraPosition(result.camera));
  }

  static CameraPosition _cameraPosition(mln.Camera camera) => CameraPosition(
    target: LatLng(camera.center.latitude, camera.center.longitude),
    zoom: camera.zoom,
    bearing: camera.bearing,
    tilt: camera.pitch,
  );

  /// `CameraPosition.fromMap` is for tests only, so the spike reads the map
  /// that `CameraPosition.toMap` writes itself.
  static CameraPosition? _positionFromMap(Object? json) {
    if (json is! Map) return null;
    final target = json['target'] as List<dynamic>;
    return CameraPosition(
      target: LatLng(
        (target[0] as num).toDouble(),
        (target[1] as num).toDouble(),
      ),
      zoom: (json['zoom'] as num?)?.toDouble() ?? 0,
      bearing: (json['bearing'] as num?)?.toDouble() ?? 0,
      tilt: (json['tilt'] as num?)?.toDouble() ?? 0,
    );
  }

  static mln.CameraOptions _cameraOptions(CameraPosition position) =>
      mln.CameraOptions(
        center: mln.LatLng(
          latitude: position.target.latitude,
          longitude: position.target.longitude,
        ),
        zoom: position.zoom,
        bearing: position.bearing,
        pitch: position.tilt,
      );

  /// The common camera updates; the rest come with the full codec.
  Future<mln.CameraOptions?> _target(CameraUpdate update) async {
    final json = update.toJson() as List<dynamic>;
    final current = (await _renderer!.map.getCamera()).camera;
    final zoom = current.zoom;
    mln.LatLng latLng(Object? value) {
      final list = value! as List<dynamic>;
      return mln.LatLng(
        latitude: (list[0] as num).toDouble(),
        longitude: (list[1] as num).toDouble(),
      );
    }

    return switch (json) {
      ['newCameraPosition', final Map<dynamic, dynamic> position] =>
        _cameraOptions(_positionFromMap(position)!),
      ['newLatLng', final target] => mln.CameraOptions(center: latLng(target)),
      ['newLatLngZoom', final target, final num z] => mln.CameraOptions(
        center: latLng(target),
        zoom: z.toDouble(),
      ),
      ['zoomIn'] => mln.CameraOptions(zoom: zoom + 1),
      ['zoomOut'] => mln.CameraOptions(zoom: zoom - 1),
      ['zoomTo', final num z] => mln.CameraOptions(zoom: z.toDouble()),
      ['zoomBy', final num by, ...] => mln.CameraOptions(
        zoom: zoom + by.toDouble(),
      ),
      ['bearingTo', final num b] => mln.CameraOptions(bearing: b.toDouble()),
      ['tiltTo', final num t] => mln.CameraOptions(pitch: t.toDouble()),
      _ => null,
    };
  }

  Future<bool?> _updateCamera(
    CameraUpdate update,
    mln.CameraUpdateMode mode,
    Duration? duration,
  ) async {
    final renderer = await _ready.future;
    final camera = await _target(update);
    if (camera == null) {
      throw UnimplementedError(
        'maplibre_gl_native: camera update ${update.toJson()} is not '
        'supported yet.',
      );
    }
    await renderer.map.updateCamera(
      mln.CameraUpdate(
        mode: mode,
        camera: camera,
        animation: mln.AnimationOptions(
          durationMs: duration?.inMilliseconds.toDouble(),
        ),
      ),
    );
    return true;
  }

  @override
  Future<bool?> moveCamera(CameraUpdate cameraUpdate) =>
      _updateCamera(cameraUpdate, mln.CameraUpdateMode.jump, null);

  @override
  Future<bool?> animateCamera(
    CameraUpdate cameraUpdate, {
    Duration? duration,
  }) => _updateCamera(cameraUpdate, mln.CameraUpdateMode.ease, duration);

  @override
  Future<CameraPosition?> updateMapOptions(
    Map<String, dynamic> optionsUpdate,
  ) async => null;

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    live.remove(this);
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

  void _ensureCreated(Size size) {
    if (_creating) {
      final renderer = widget.platform.renderer;
      if (renderer != null) unawaited(renderer.resize(_extent(size)));
      return;
    }
    _creating = true;
    final id = _nextId++;
    unawaited(
      widget.platform
          ._create(_extent(size), widget.creationParams)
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
      if (size.isEmpty || !size.isFinite) return const SizedBox.expand();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ensureCreated(size);
      });
      final renderer = widget.platform.renderer;
      if (renderer == null) return const SizedBox.expand();
      return MapGestures(
        map: renderer.map,
        child: Texture(textureId: renderer.textureId),
      );
    },
  );
}
