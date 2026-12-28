import 'package:flutter/foundation.dart';
import 'package:maplibre_gl_native/src/location/device_location.dart';
import 'package:maplibre_gl_native/src/platform/android_platform.dart';
import 'package:maplibre_gl_native/src/platform/darwin_platform.dart';
import 'package:maplibre_gl_native/src/platform/desktop_platform.dart';
import 'package:maplibre_gl_native/src/platform/frame_target.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart';

/// What the FFI engine needs from the platform it runs on.
abstract interface class NativePlatform {
  /// The platform of this process.
  static final NativePlatform current = switch (defaultTargetPlatform) {
    TargetPlatform.android => AndroidPlatform(),
    TargetPlatform.iOS || TargetPlatform.macOS => DarwinPlatform(),
    TargetPlatform.windows || TargetPlatform.linux => DesktopPlatform(),
    final other => throw UnsupportedError(
      'maplibre_gl_native does not run on $other yet.',
    ),
  };

  /// Whether the engine runs on [platform].
  static bool supports(TargetPlatform platform) =>
      !kIsWeb &&
      switch (platform) {
        TargetPlatform.android ||
        TargetPlatform.iOS ||
        TargetPlatform.macOS ||
        TargetPlatform.windows ||
        TargetPlatform.linux => true,
        TargetPlatform.fuchsia => false,
      };

  /// Prepares the C library, once per process, before the first runtime.
  void initialize();

  /// The database file of the ambient cache and offline regions: the one the
  /// platform's MapLibre SDK uses, where there is one, so switching engines
  /// keeps them.
  String get databasePath;

  /// The GPU device that maps and snapshots render with, or null to attach
  /// with the platform's default.
  GpuDeviceHandle? get device;

  /// The target that shows a map of [extent] in a Flutter texture.
  FrameTarget createTarget(LogicalExtent extent);

  /// The device's location services.
  LocationBackend createLocationBackend();
}

/// The device pixel size of [extent].
(int, int) physicalSize(LogicalExtent extent) => (
  (extent.width * extent.scaleFactor).round().clamp(1, 16384),
  (extent.height * extent.scaleFactor).round().clamp(1, 16384),
);

/// The logical size of [extent], without its scale factor.
LogicalSize logicalSize(LogicalExtent extent) =>
    LogicalSize(width: extent.width, height: extent.height);
