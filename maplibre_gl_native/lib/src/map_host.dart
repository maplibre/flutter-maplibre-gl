import 'dart:ui' show Offset;

import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// What the parts of the FFI platform need from the map they belong to.
///
/// `FfiMapPlatform` implements it; the style and feature mixins depend only
/// on it, so they live in their own files.
abstract interface class FfiMapHost {
  /// The map once it is created. Every platform call awaits it first.
  Future<mln.MapHandle> get readyMap;

  /// The map once its view had a size, for the calls that read the camera
  /// or draw with it, as takeSnapshot does. Fails with `MAP_DISPOSED` if the
  /// map goes away first.
  Future<mln.MapHandle> get sizedMap;

  /// The view of the frame on screen, for screen points that match what the
  /// user sees. Only valid after [readyMap] completed.
  ViewConverter shownView();

  /// The size of the map view in logical pixels.
  ({double width, double height}) get viewSize;

  /// Whether the platform was disposed, after which no callback may fire.
  bool get isDisposed;

  /// Whether the map refused the latest style it was given, as JSON that
  /// does not parse or is not a style. MapLibre Native then keeps the old
  /// style, where the SDKs drop it, so the calls that need a style answer
  /// STYLE_NOT_READY until another style is set.
  bool get styleRejected;

  /// The runtime events of this map, as they arrive on the UI isolate:
  /// style loaded, idle, camera, source and tile events.
  Stream<mln.RuntimeEvent> get runtimeEvents;

  /// The layers whose features report taps and drags: the annotation layers
  /// added with `enableInteraction`. The style mixin keeps it up to date.
  Set<String> get interactiveLayerIds;

  /// Converts a point of the map view to the payload `point` and `latLng`
  /// that maplibre_gl's click callbacks take.
  Map<String, dynamic> pointEvent(Offset point);
}

/// Converts between the screen points and the locations of one view of
/// [map]: [view], or the map's current view when it is null.
final class ViewConverter {
  const ViewConverter(this.map, [this.view]);

  final mln.MapHandle map;
  final mln.MapView? view;

  /// The highest latitude Web Mercator draws.
  static const _maxLatitude = 85.051128779806604;

  /// The locations drawn at [points], their longitudes within -180 and 180,
  /// or in the copy of the world each point is in when [wrapped] is false.
  List<mln.LatLng> latLngsAt(
    List<mln.ScreenPoint> points, {
    bool wrapped = true,
  }) => map.latLngsForPixels(points, wrapped, view: view);

  mln.LatLng latLngAt(mln.ScreenPoint point) => latLngsAt([point]).single;

  /// Where [locations] draw, in the copy of the world nearest the camera.
  List<mln.ScreenPoint> pointsOf(List<mln.LatLng> locations) =>
      map.pixelsForLatLngs(locations, view: view);

  mln.ScreenPoint pointOf(mln.LatLng location) => pointsOf([location]).single;

  /// How many meters a pixel covers at [latitude] and the view's zoom,
  /// ignoring pitch.
  double metersPerPixelAtLatitude(double latitude) {
    final center = (view ?? map.getSnapshot().view).camera.center;
    return map
            .getLocationInfo(
              mln.ViewLocationInfoField.metersPerPixel,
              view: view,
              coordinate: mln.LatLng(
                latitude: latitude.clamp(-_maxLatitude, _maxLatitude),
                longitude: center.longitude,
              ),
            )
            .metersPerPixel ??
        0;
  }
}
