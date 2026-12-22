import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:maplibre_gl_native/src/darwin/darwin_plugin.dart';
import 'package:maplibre_gl_native/src/location/device_location.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

typedef _LocationCallback =
    Void Function(
      Double,
      Double,
      Double,
      Double,
      Double,
      Double,
      Double,
      Double,
    );
typedef _HeadingCallback =
    Void Function(Double, Double, Double, Double, Double, Double, Double);

final void Function(Pointer<NativeFunction<_LocationCallback>>, bool, double)
_start =
    DarwinPlugin.lookup<
          Void Function(
            Pointer<NativeFunction<_LocationCallback>>,
            Bool,
            Double,
          )
        >('maplibre_gl_native_location_start')
        .asFunction();
final void Function() _stop = DarwinPlugin.lookup<Void Function()>(
  'maplibre_gl_native_location_stop',
).asFunction();
final void Function(Pointer<NativeFunction<_HeadingCallback>>) _startHeading =
    DarwinPlugin.lookup<
          Void Function(Pointer<NativeFunction<_HeadingCallback>>)
        >(
          'maplibre_gl_native_heading_start',
        )
        .asFunction();
final void Function() _stopHeading = DarwinPlugin.lookup<Void Function()>(
  'maplibre_gl_native_heading_stop',
).asFunction();
final bool Function(Pointer<Double>) _last =
    DarwinPlugin.lookup<Bool Function(Pointer<Double>)>(
      'maplibre_gl_native_location_last',
    ).asFunction();

/// The device location on iOS and macOS, from Core Location in the plugin.
///
/// Each location carries the last heading of the compass while it runs, as
/// MapLibre iOS reports it (macOS has no compass). The two callbacks serve every start and live as
/// long as the backend: a callback closed on a restart would drop the location
/// on its way.
final class DarwinLocationBackend implements LocationBackend {
  /// Stops the updates and the compass that a previous isolate may have
  /// left running, with callbacks of that isolate.
  DarwinLocationBackend() {
    _stop();
    _stopHeading();
  }

  void Function(UserLocation location)? _onLocation;
  void Function(double heading)? _onHeading;
  UserHeading? _lastHeading;

  late final NativeCallable<_LocationCallback> _location =
      NativeCallable<_LocationCallback>.listener(
        (
          double latitude,
          double longitude,
          double altitude,
          double course,
          double speed,
          double horizontalAccuracy,
          double verticalAccuracy,
          double time,
        ) => _onLocation?.call(
          _userLocation([
            latitude,
            longitude,
            altitude,
            course,
            speed,
            horizontalAccuracy,
            verticalAccuracy,
            time,
          ], _lastHeading),
        ),
      )..keepIsolateAlive = false;

  late final NativeCallable<_HeadingCallback> _heading =
      NativeCallable<_HeadingCallback>.listener((
        double trueHeading,
        double magneticHeading,
        double accuracy,
        double x,
        double y,
        double z,
        double time,
      ) {
        if (_onHeading == null) return;
        _lastHeading = UserHeading(
          magneticHeading: magneticHeading,
          trueHeading: trueHeading,
          headingAccuracy: accuracy,
          x: x,
          y: y,
          z: z,
          timestamp: DateTime.fromMillisecondsSinceEpoch(time.toInt()),
        );
        // A negative true heading is invalid, as without the location.
        _onHeading?.call(trueHeading >= 0 ? trueHeading : magneticHeading);
      })..keepIsolateAlive = false;

  @override
  bool start(
    LocationRequest request,
    void Function(UserLocation location) onLocation,
  ) {
    _onLocation = onLocation;
    _start(
      _location.nativeFunction,
      request.priority == LocationPriority.highAccuracy,
      request.displacement,
    );
    // Core Location asks for the authorization itself, and starts once the
    // app has it, as MapLibre iOS does.
    return true;
  }

  @override
  void stop() {
    _stop();
    _onLocation = null;
  }

  @override
  void startCompass(void Function(double heading) onHeading) {
    _onHeading = onHeading;
    _startHeading(_heading.nativeFunction);
  }

  @override
  void stopCompass() {
    _stopHeading();
    _onHeading = null;
    _lastHeading = null;
  }

  @override
  Future<UserLocation?> lastKnown() async {
    final values = calloc<Double>(8);
    try {
      if (!_last(values)) return null;
      return _userLocation([for (var i = 0; i < 8; i++) values[i]], null);
    } finally {
      calloc.free(values);
    }
  }
}

/// A location of the plugin, with Core Location's values as MapLibre iOS
/// reports them, invalid course and speed included.
UserLocation _userLocation(List<double> values, UserHeading? heading) =>
    UserLocation(
      position: LatLng(values[0], values[1]),
      altitude: values[2],
      bearing: values[3],
      speed: values[4],
      horizontalAccuracy: values[5],
      verticalAccuracy: values[6],
      timestamp: DateTime.fromMillisecondsSinceEpoch(values[7].toInt()),
      heading: heading,
    );
