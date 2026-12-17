import 'package:maplibre_gl_native/src/frame_pacing.dart';

/// Switches maplibre_gl to the FFI engine. On the web, which has no
/// dart:ffi, it does nothing, so code shared with the web compiles.
abstract final class MapLibreGlNative {
  /// Does nothing on the web, where maplibre_gl keeps MapLibre GL JS.
  static void use({FramePacing pacing = FramePacing.dartDemand}) {}

  /// Null: no map renders with the FFI engine on the web.
  static FrameStats? get frameStats => null;
}
