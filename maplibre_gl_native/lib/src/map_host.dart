import 'dart:ui' show Offset;

import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// What the parts of the FFI platform need from the map they belong to.
///
/// `FfiMapPlatform` implements it; the style and feature mixins depend only
/// on it, so they live in their own files.
abstract interface class FfiMapHost {
  /// The map once it is created. Every platform call awaits it first.
  Future<mln.MapHandle> get readyMap;

  /// The projection of the frame on screen, for screen points that match what
  /// the user sees. Only valid after [readyMap] completed.
  mln.MapProjectionHandle shownProjection();

  /// The size of the map view in logical pixels.
  ({double width, double height}) get viewSize;

  /// Whether the platform was disposed, after which no callback may fire.
  bool get isDisposed;

  /// Converts a point of the map view to the payload `point` and `latLng`
  /// that maplibre_gl's click callbacks take.
  Map<String, dynamic> pointEvent(Offset point);
}
