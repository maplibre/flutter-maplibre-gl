import 'package:maplibre_gl_native/src/map_host.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

/// Sources, layers, their properties and filters, and the style's root
/// properties, on the FFI engine.
mixin FfiStyleApi on MapLibrePlatform implements FfiMapHost {}
