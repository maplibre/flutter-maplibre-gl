/// Experimental engine for maplibre_gl that renders with the MapLibre Native
/// C API through dart:ffi, on Android, iOS, macOS, Windows and Linux.
///
/// ```dart
/// void main() {
///   MapLibreGlNative.use();
///   runApp(const MyApp());
/// }
/// ```
///
/// The library also compiles for the web, where [MapLibreGlNative.use] does
/// nothing.
library;

export 'src/engine_stub.dart' if (dart.library.ffi) 'src/engine_ffi.dart';
export 'src/frame_pacing.dart' show FramePacing, FrameStats;
