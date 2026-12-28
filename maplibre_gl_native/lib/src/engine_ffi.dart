import 'package:flutter/foundation.dart';
import 'package:maplibre_gl_native/src/ffi_map_platform.dart';
import 'package:maplibre_gl_native/src/frame_pacing.dart';
import 'package:maplibre_gl_native/src/global/ffi_global_platform.dart';
import 'package:maplibre_gl_native/src/location/device_location.dart';
import 'package:maplibre_gl_native/src/platform/native_platform.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

/// Switches maplibre_gl to the FFI engine.
abstract final class MapLibreGlNative {
  /// Makes every map built from now on render with the FFI engine. Call it
  /// before `runApp()`. Does nothing on other platforms.
  ///
  /// [pacing] defaults to [FramePacing.dartDemand]: on Android the library's
  /// pacing follows the main thread's looper, which in Flutter also runs Dart,
  /// so it is no steadier and drops more frames while Dart is busy
  /// (maplibre/maplibre-native-ffi#1866).
  static void use({FramePacing pacing = FramePacing.dartDemand}) {
    if (!NativePlatform.supports(defaultTargetPlatform)) return;
    MapLibrePlatform.createInstance = () => FfiMapPlatform(pacing);
    // Offline regions, the cache and the HTTP headers, on the same database
    // file as MapLibre Android and iOS.
    MapLibreGlobalPlatform.instance = FfiGlobalPlatform();
    // The device location of PlatformLocationSource, shared by every map.
    // Created now, not with the first map: it stops whatever a previous
    // isolate left running, as after a hot restart, before the native side
    // calls back into an isolate that is gone.
    final location = NativePlatform.current.createLocationBackend();
    DeviceLocation.locationBackend = () => location;
  }

  /// Called by Flutter at startup on macOS, Windows and Linux, where
  /// maplibre_gl has no other engine, so an app there needs no call to [use].
  static void registerWith() => use();

  /// The frame counters of the map built last, or null without one. For
  /// benchmarks.
  static FrameStats? get frameStats =>
      FfiMapPlatform.live.lastOrNull?.renderer?.stats;
}
