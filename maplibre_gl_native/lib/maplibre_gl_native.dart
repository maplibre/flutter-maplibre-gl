/// Experimental engine for maplibre_gl that renders with the MapLibre Native
/// C API through dart:ffi, on Android, iOS, macOS, Windows and Linux.
///
/// ```dart
/// void main() {
///   MapLibreGlNative.use();
///   runApp(const MyApp());
/// }
/// ```
library;

import 'package:flutter/foundation.dart';
import 'package:maplibre_gl_native/src/ffi_map_platform.dart';
import 'package:maplibre_gl_native/src/global/ffi_global_platform.dart';
import 'package:maplibre_gl_native/src/map_renderer.dart';
import 'package:maplibre_gl_native/src/platform/native_platform.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

export 'src/ffi_map_platform.dart' show FfiMapPlatform;
export 'src/map_renderer.dart' show FramePacing, FrameStats;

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
  }

  /// Called by Flutter at startup on macOS, Windows and Linux, where
  /// maplibre_gl has no other engine, so an app there needs no call to [use].
  static void registerWith() => use();
}
