import 'package:maplibre_gl_native/src/android/android_location.dart';
import 'package:maplibre_gl_native/src/android/android_surface.dart';
import 'package:maplibre_gl_native/src/location/device_location.dart';
import 'package:maplibre_gl_native/src/platform/frame_target.dart';
import 'package:maplibre_gl_native/src/platform/native_platform.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart';

final class AndroidPlatform implements NativePlatform {
  @override
  void initialize() => initializeAndroid();

  @override
  late final String databasePath = '${androidFilesDir()}/mbgl-offline.db';

  /// OpenGL ES, for the life of the process: it runs on every device Flutter
  /// supports, while Vulkan 1.1 drivers are missing or unreliable on many
  /// older ones.
  @override
  late final GpuDeviceHandle device = GpuDeviceHandle.create(
    options: GpuDeviceOptions(backend: RenderBackend.openGl),
  );

  @override
  LocationBackend createLocationBackend() => AndroidLocationBackend();

  @override
  FrameTarget createTarget(LogicalExtent extent) {
    initialize();
    return _WindowTarget(extent);
  }
}

/// Presents to the native window of a Flutter SurfaceProducer's Surface:
/// zero copy, and Flutter shows the newest image there by itself.
final class _WindowTarget extends FrameTarget {
  _WindowTarget(LogicalExtent extent) {
    final (width, height) = physicalSize(extent);
    _texture = AndroidSurfaceTexture(width, height);
  }

  late final AndroidSurfaceTexture _texture;

  @override
  int get textureId => _texture.textureId;

  static RenderTarget _target(LogicalExtent extent, NativePointer window) =>
      RenderTarget.androidWindow(
        AndroidWindowTarget(logicalSize: logicalSize(extent), window: window),
      );

  @override
  Future<void> attach(
    MapHandle map,
    LogicalExtent extent,
    RenderAttachOptions options,
  ) => _texture.withWindow(
    (window) => map.attachTarget(
      _target(extent, window),
      options,
      device: NativePlatform.current.device,
    ),
  );

  /// Flutter may hand out a new Surface for the new size, which the map
  /// then moves to.
  @override
  Future<void> resize(MapHandle map, LogicalExtent extent) async {
    final (width, height) = physicalSize(extent);
    if (_texture.resize(width, height)) {
      await _texture.withWindow(
        (window) => map.setTarget(_target(extent, window)),
      );
    } else {
      await map.resize(extent);
    }
  }

  @override
  void dispose() => _texture.dispose();
}
