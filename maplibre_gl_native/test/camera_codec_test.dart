import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/camera_codec.dart';
import 'package:maplibre_gl_native/src/map_gestures.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

void main() {
  const current = mln.Camera(
    center: mln.LatLng(latitude: 45, longitude: 7),
    zoom: 5,
    bearing: 30,
    pitch: 10,
  );
  const center = mln.ScreenPoint(x: 200, y: 400);

  mln.LatLngBounds? fittedBounds;
  mln.EdgeInsets? fittedPadding;
  mln.ScreenPoint? askedPoint;

  Future<mln.CameraOptions> target(CameraUpdate update) => CameraCodec.target(
    update,
    current: () async => current,
    viewCenter: center,
    fitBounds: (bounds, padding) async {
      fittedBounds = bounds;
      fittedPadding = padding;
      return const mln.CameraOptions(zoom: 3);
    },
    latLngAt: (point) {
      askedPoint = point;
      return const mln.LatLng(latitude: 1, longitude: 2);
    },
  );

  test('newCameraPosition sets every field', () async {
    final camera = await target(
      CameraUpdate.newCameraPosition(
        const CameraPosition(
          target: LatLng(10, 20),
          zoom: 4,
          bearing: 90,
          tilt: 30,
        ),
      ),
    );
    expect(camera.center, const mln.LatLng(latitude: 10, longitude: 20));
    expect(camera.zoom, 4);
    expect(camera.bearing, 90);
    expect(camera.pitch, 30);
  });

  test('newLatLngZoom moves and zooms', () async {
    final camera = await target(
      CameraUpdate.newLatLngZoom(const LatLng(1, 2), 8),
    );
    expect(camera.center, const mln.LatLng(latitude: 1, longitude: 2));
    expect(camera.zoom, 8);
    expect(camera.bearing, isNull);
  });

  test('relative zooms add to the current zoom', () async {
    expect((await target(CameraUpdate.zoomIn())).zoom, 6);
    expect((await target(CameraUpdate.zoomOut())).zoom, 4);
    expect((await target(CameraUpdate.zoomBy(1.5))).zoom, 6.5);
  });

  test('zoomBy with a focus anchors there', () async {
    final camera = await target(
      CameraUpdate.zoomBy(-1, const Offset(10, 20)),
    );
    expect(camera.zoom, 4);
    expect(camera.anchor, const mln.ScreenPoint(x: 10, y: 20));
  });

  test('scrollBy centers on the point the offset reaches', () async {
    final camera = await target(CameraUpdate.scrollBy(50, -75));
    expect(askedPoint, const mln.ScreenPoint(x: 250, y: 325));
    expect(camera.center, const mln.LatLng(latitude: 1, longitude: 2));
  });

  test('newLatLngBounds fits with the given padding', () async {
    final camera = await target(
      CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: const LatLng(-10, -20),
          northeast: const LatLng(10, 20),
        ),
        left: 1,
        top: 2,
        right: 3,
        bottom: 4,
      ),
    );
    expect(camera.zoom, 3);
    expect(
      fittedBounds,
      const mln.LatLngBounds(
        southwest: mln.LatLng(latitude: -10, longitude: -20),
        northeast: mln.LatLng(latitude: 10, longitude: 20),
      ),
    );
    expect(
      fittedPadding,
      const mln.EdgeInsets(left: 1, top: 2, right: 3, bottom: 4),
    );
  });

  test('absolute angles and a negative tilt clamped to 0', () async {
    expect((await target(CameraUpdate.bearingTo(45))).bearing, 45);
    expect((await target(CameraUpdate.tiltTo(-5))).pitch, 0);
  });

  test('positionFromMap reads what CameraPosition.toMap writes', () {
    const position = CameraPosition(
      target: LatLng(45.07, 7.68),
      zoom: 3,
      bearing: 12,
      tilt: 5,
    );
    final read = CameraCodec.positionFromMap(position.toMap());
    expect(read, position);
  });

  test('position reports the longitude within -180 and 180', () {
    CameraPosition at(double longitude) => CameraCodec.position(
      mln.Camera(center: mln.LatLng(latitude: 1, longitude: longitude)),
    );
    expect(at(190).target, const LatLng(1, -170));
    expect(at(-540).target, const LatLng(1, -180));
    expect(at(180).target, const LatLng(1, 180));
    expect(at(-30).target, const LatLng(1, -30));
  });

  test('nearestLongitude picks the copy of the world nearest', () {
    expect(CameraCodec.nearestLongitude(-170, 170), 190);
    expect(CameraCodec.nearestLongitude(170, -170), -190);
    expect(CameraCodec.nearestLongitude(10, 380), 370);
    expect(CameraCodec.nearestLongitude(10, 20), 10);
  });

  test('sdkCameraSettings keep the camera limits of the SDKs', () {
    final settings = CameraCodec.sdkCameraSettings;
    // 60 degrees of tilt and any bearing at every zoom.
    expect(settings.maxPitch, const mln.PitchLimit.fixed(60));
    expect(settings.bearingLimit, const mln.BearingLimit.free());
    // No rubber band past a limit on any axis.
    expect(settings.elasticity, const mln.CameraElasticity());
    expect(settings.globePanMode, mln.GlobePanMode.turntable);
    // Only the bearing snaps, to north, within 7 degrees, as iOS does.
    final detents = settings.detents!;
    expect(detents.zoom, const mln.AxisDetent());
    expect(detents.pitch, const mln.AxisDetent());
    expect(detents.bearing.spacing, 360);
    expect(detents.bearing.offset, 0);
    expect(detents.bearing.strength, 0);
    expect(detents.bearing.snapTolerance, 7);
    // No haptic notches.
    final notches = settings.notches!;
    for (final axis in [notches.zoom, notches.bearing, notches.pitch]) {
      expect(axis.notches, isEmpty);
    }
    // The rest keeps the map's own settings.
    expect(settings.bounds, isNull);
    expect(settings.minZoom, isNull);
    expect(settings.maxZoom, isNull);
    expect(settings.padding, isNull);
  });

  test('gesture flags read the options map', () {
    final flags = GestureFlags()
      ..apply({'rotateGesturesEnabled': false, 'tiltGesturesEnabled': false});
    expect(flags.rotate, isFalse);
    expect(flags.tilt, isFalse);
    expect(flags.zoom, isTrue);
  });

  test('zoomTo and a map that is not a camera position', () async {
    expect((await target(CameraUpdate.zoomTo(11))).zoom, 11);
    expect(CameraCodec.positionFromMap('not a map'), isNull);
  });

  test('updates with NaN fail with the messages of the other platforms', () {
    const nan = double.nan;
    const coordinates = CameraCodec.nonFiniteCoordinates;
    const values = CameraCodec.nonFiniteValues;
    final cases = {
      CameraUpdate.newLatLng(const LatLng(nan, 0)): coordinates,
      CameraUpdate.newCameraPosition(
        const CameraPosition(target: LatLng(0, nan)),
      ): coordinates,
      CameraUpdate.newCameraPosition(
        const CameraPosition(target: LatLng(0, 0), zoom: nan),
      ): values,
      CameraUpdate.newLatLngZoom(const LatLng(1, 1), nan): values,
      CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: const LatLng(0, 0),
          northeast: const LatLng(1, nan),
        ),
      ): coordinates,
      CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: const LatLng(0, 0),
          northeast: const LatLng(1, 1),
        ),
        left: double.infinity,
      ): values,
      CameraUpdate.zoomTo(nan): values,
      CameraUpdate.tiltTo(nan): values,
      CameraUpdate.zoomBy(1, const Offset(nan, 0)): values,
      CameraUpdate.scrollBy(0, nan): values,
      CameraUpdate.zoomIn(): null,
      CameraUpdate.newLatLngZoom(const LatLng(1, 1), 3): null,
    };
    for (final MapEntry(key: update, value: message) in cases.entries) {
      expect(CameraCodec.updateError(update), message, reason: '$update');
    }
  });

  group('easing', () {
    const nativeEaseOut = null;
    const exact = {
      CameraAnimationInterpolation.linear: mln.UnitBezier(x2: 1, y2: 1),
      CameraAnimationInterpolation.easeInOut: mln.UnitBezier(
        x1: 0.42,
        x2: 0.58,
        y2: 1,
      ),
      CameraAnimationInterpolation.easeOut: mln.UnitBezier(x2: 0.58, y2: 1),
      CameraAnimationInterpolation.fastOutLinearIn: mln.UnitBezier(
        x1: 0.4,
        x2: 1,
        y2: 1,
      ),
    };

    mln.UnitBezier? easing(
      CameraAnimationInterpolation? interpolation,
      TargetPlatform platform,
    ) => CameraCodec.easing(interpolation, platform: platform);

    test('Android eases out along every curve but linear', () {
      for (final interpolation in CameraAnimationInterpolation.values) {
        expect(
          easing(interpolation, TargetPlatform.android),
          interpolation == CameraAnimationInterpolation.linear
              ? exact[interpolation]
              : nativeEaseOut,
          reason: '$interpolation',
        );
      }
    });

    test('iOS eases along the curves that start at (0, 0)', () {
      const ios = TargetPlatform.iOS;
      expect(easing(CameraAnimationInterpolation.easeInOut, ios), isNull);
      expect(
        easing(CameraAnimationInterpolation.easeOut, ios),
        exact[CameraAnimationInterpolation.easeOut],
      );
      expect(
        easing(CameraAnimationInterpolation.fastOutLinearIn, ios),
        const mln.UnitBezier(x2: 0.4),
      );
    });

    test('desktop eases along each curve exactly', () {
      for (final platform in [
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      ]) {
        for (final MapEntry(key: interpolation, value: curve)
            in exact.entries) {
          expect(
            easing(interpolation, platform),
            curve,
            reason: '$interpolation on $platform',
          );
        }
      }
    });

    test('no interpolation is the native ease out everywhere', () {
      for (final platform in TargetPlatform.values) {
        expect(easing(null, platform), nativeEaseOut, reason: '$platform');
      }
    });
  });
}
