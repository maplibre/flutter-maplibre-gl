/// Experimental engine for maplibre_gl that renders with the MapLibre Native
/// C API through dart:ffi, on Android only for now.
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
import 'package:maplibre_gl_native/src/map_renderer.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

export 'src/ffi_map_platform.dart' show FfiMapPlatform;
export 'src/map_renderer.dart' show FramePacing, FrameStats;

/// Switches maplibre_gl to the FFI engine.
abstract final class MapLibreGlNative {
  /// Makes every map built from now on render with the FFI engine. Call it
  /// before `runApp()`. Does nothing outside Android.
  static void use({FramePacing pacing = FramePacing.library}) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    MapLibrePlatform.createInstance = () => FfiMapPlatform(pacing);
  }
}
