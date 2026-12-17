import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// Converts between maplibre_gl's camera types and the C API's.
///
/// maplibre_gl hands camera updates over as the JSON lists that
/// `CameraUpdate.toJson()` writes, the same on every platform. Screen
/// distances and points are logical pixels there and in the C API.
abstract final class CameraCodec {
  static mln.LatLng latLng(LatLng value) =>
      mln.LatLng(latitude: value.latitude, longitude: value.longitude);

  static LatLng fromLatLng(mln.LatLng value) =>
      LatLng(value.latitude, value.longitude);

  static mln.LatLng _latLngJson(Object? json) {
    final list = json! as List<dynamic>;
    return mln.LatLng(
      latitude: (list[0] as num).toDouble(),
      longitude: (list[1] as num).toDouble(),
    );
  }

  static mln.LatLngBounds _boundsJson(Object? json) {
    final list = json! as List<dynamic>;
    return mln.LatLngBounds(
      southwest: _latLngJson(list[0]),
      northeast: _latLngJson(list[1]),
    );
  }

  /// [camera] as maplibre_gl reports it. The engine keeps the copy of the
  /// world the camera is in, so its longitude can leave -180 to 180; the
  /// target is reported wrapped, as the engine reported it before.
  static CameraPosition position(mln.Camera camera) => CameraPosition(
    target: LatLng(
      camera.center.latitude,
      wrapLongitude(camera.center.longitude),
    ),
    zoom: camera.zoom,
    bearing: camera.bearing,
    tilt: camera.pitch,
  );

  /// [longitude] moved into -180 to 180 by whole turns. A longitude in that
  /// range, 180 included, stays as it is.
  static double wrapLongitude(double longitude) =>
      longitude >= -180 && longitude <= 180
      ? longitude
      : (longitude + 180) % 360 - 180;

  /// [longitude] moved by whole turns to the copy of the world nearest
  /// [reference], so a camera move from [reference] takes the shortest way,
  /// as MapLibre Native's SDKs move a camera that no bounds hold.
  static double nearestLongitude(double longitude, double reference) =>
      longitude + 360 * ((reference - longitude) / 360).roundToDouble();

  /// Map settings that keep the camera as the Android and iOS SDKs have it,
  /// where the engine's defaults differ: a flat pitch limit of 60 degrees,
  /// a free bearing at every zoom, no rubber band past the limits, globe
  /// pans that keep the bearing, and gestures that only snap to north after
  /// a glide, without the resistance near it. Notches stay off, as the
  /// plugin plays no haptics.
  static final mln.MapOptions sdkCameraSettings = mln.MapOptions(
    maxPitch: const mln.PitchLimit.fixed(60),
    bearingLimit: const mln.BearingLimit.free(),
    elasticity: const mln.CameraElasticity(),
    globePanMode: mln.GlobePanMode.turntable,
    detents: const mln.CameraDetents(
      bearing: mln.AxisDetent(
        spacing: 360,
        snapTolerance: 7,
        snapDurationMs: 300,
      ),
    ),
    notches: mln.CameraNotches(
      zoom: mln.AxisNotches(),
      bearing: mln.AxisNotches(),
      pitch: mln.AxisNotches(),
    ),
  );

  static mln.CameraOptions options(CameraPosition position) =>
      mln.CameraOptions(
        center: latLng(position.target),
        zoom: position.zoom,
        bearing: position.bearing,
        pitch: position.tilt,
      );

  /// Reads the map that `CameraPosition.toMap()` writes.
  /// `CameraPosition.fromMap` is for tests only.
  static CameraPosition? positionFromMap(Object? json) {
    if (json is! Map) return null;
    final target = json['target'] as List<dynamic>;
    return CameraPosition(
      target: LatLng(
        (target[0] as num).toDouble(),
        (target[1] as num).toDouble(),
      ),
      zoom: (json['zoom'] as num?)?.toDouble() ?? 0,
      bearing: (json['bearing'] as num?)?.toDouble() ?? 0,
      tilt: (json['tilt'] as num?)?.toDouble() ?? 0,
    );
  }

  /// The message of a latitude or longitude that is NaN or infinite.
  static const nonFiniteCoordinates =
      'Latitude and longitude must be finite numbers.';

  /// The message of a zoom, angle, offset or padding that is NaN or
  /// infinite.
  static const nonFiniteValues =
      'Zoom, bearing, tilt, offsets and padding must be finite numbers.';

  /// Why [update] cannot move the camera, or null when it can: a coordinate,
  /// then any other value, that is NaN or infinite. The same checks and
  /// messages as Android, iOS and web.
  static String? updateError(CameraUpdate update) {
    final json = update.toJson() as List<dynamic>;
    final coordinates = <Object?>[];
    final values = <Object?>[];
    switch (json.first) {
      case 'newCameraPosition':
        final position = json[1] as Map<dynamic, dynamic>;
        coordinates.add(position['target']);
        values.addAll([
          position['bearing'],
          position['tilt'],
          position['zoom'],
        ]);
      case 'newLatLng':
        coordinates.add(json[1]);
      case 'newLatLngBounds':
        coordinates.addAll(json[1] as List<dynamic>);
        values.addAll(json.skip(2));
      case 'newLatLngZoom':
        coordinates.add(json[1]);
        values.add(json[2]);
      case 'zoomBy':
        values.add(json[1]);
        if (json.length > 2) values.addAll(json[2] as List<dynamic>);
      default:
        values.addAll(json.skip(1));
    }
    bool finite(Object? value) => value is! num || value.isFinite;
    if (!coordinates.every((c) => c is List && c.every(finite))) {
      return nonFiniteCoordinates;
    }
    return values.every(finite) ? null : nonFiniteValues;
  }

  /// The camera that [update] asks for, given the map's [current] camera,
  /// which only the updates relative to it read: an absolute one starts
  /// without waiting for the map.
  ///
  /// [fitBounds] answers the camera that shows a bounds with a padding, which
  /// only the map can work out. Throws a [PlatformException] with code
  /// `INVALID_ARGUMENT` for an update it does not know, as the other
  /// platforms do.
  static Future<mln.CameraOptions> target(
    CameraUpdate update, {
    required Future<mln.Camera> Function() current,
    required mln.ScreenPoint viewCenter,
    required Future<mln.CameraOptions> Function(
      mln.LatLngBounds bounds,
      mln.EdgeInsets padding,
    )
    fitBounds,
    required mln.LatLng Function(mln.ScreenPoint point) latLngAt,
  }) async {
    final json = update.toJson() as List<dynamic>;
    double d(Object? value) => (value! as num).toDouble();
    return switch (json) {
      ['newCameraPosition', final Map<dynamic, dynamic> map] => options(
        positionFromMap(map)!,
      ),
      ['newLatLng', final target] => mln.CameraOptions(
        center: _latLngJson(target),
      ),
      ['newLatLngZoom', final target, final zoom] => mln.CameraOptions(
        center: _latLngJson(target),
        zoom: d(zoom),
      ),
      [
        'newLatLngBounds',
        final bounds,
        final left,
        final top,
        final right,
        final bottom,
      ] =>
        // Keeps the bearing and pitch the camera has, as the Android and iOS
        // SDKs do.
        (await fitBounds(
          _boundsJson(bounds),
          mln.EdgeInsets(
            left: d(left),
            top: d(top),
            right: d(right),
            bottom: d(bottom),
          ),
        )),
      ['scrollBy', final dx, final dy] => mln.CameraOptions(
        center: latLngAt(
          mln.ScreenPoint(x: viewCenter.x + d(dx), y: viewCenter.y + d(dy)),
        ),
      ),
      ['zoomBy', final amount] => mln.CameraOptions(
        zoom: (await current()).zoom + d(amount),
      ),
      ['zoomBy', final amount, final List<dynamic> focus] => mln.CameraOptions(
        zoom: (await current()).zoom + d(amount),
        anchor: mln.ScreenPoint(x: d(focus[0]), y: d(focus[1])),
      ),
      ['zoomIn'] => mln.CameraOptions(zoom: (await current()).zoom + 1),
      ['zoomOut'] => mln.CameraOptions(zoom: (await current()).zoom - 1),
      ['zoomTo', final zoom] => mln.CameraOptions(zoom: d(zoom)),
      ['bearingTo', final bearing] => mln.CameraOptions(bearing: d(bearing)),
      ['tiltTo', final tilt] => mln.CameraOptions(
        // MapLibre Native caps the pitch; the SDKs clamp rather than fail.
        pitch: math.max(0, d(tilt)),
      ),
      _ => throw PlatformException(
        code: 'INVALID_ARGUMENT',
        message: 'Unknown camera update: $json',
      ),
    };
  }

  /// The cubic Bezier of an `easeCamera` interpolation (see
  /// [CameraAnimationInterpolation]). Android and iOS ease as their SDK does:
  /// Android along MapLibre Native's ease out for every curve but linear, iOS
  /// along the curves that start at (0, 0). Desktop has no SDK to match and
  /// eases along each curve exactly. Null is MapLibre Native's own ease out.
  static mln.UnitBezier? easing(
    CameraAnimationInterpolation? interpolation, {
    TargetPlatform? platform,
  }) {
    final target = platform ?? defaultTargetPlatform;
    final ios = target == TargetPlatform.iOS;
    final desktop = switch (target) {
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux => true,
      _ => false,
    };
    return switch (interpolation) {
      CameraAnimationInterpolation.linear => const mln.UnitBezier(
        x2: 1,
        y2: 1,
      ),
      CameraAnimationInterpolation.easeInOut when desktop =>
        const mln.UnitBezier(x1: 0.42, x2: 0.58, y2: 1),
      CameraAnimationInterpolation.easeOut when ios || desktop =>
        const mln.UnitBezier(x2: 0.58, y2: 1),
      CameraAnimationInterpolation.fastOutLinearIn when ios =>
        const mln.UnitBezier(x2: 0.4),
      CameraAnimationInterpolation.fastOutLinearIn when desktop =>
        const mln.UnitBezier(x1: 0.4, x2: 1, y2: 1),
      _ => null,
    };
  }
}
