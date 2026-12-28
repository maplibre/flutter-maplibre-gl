import 'dart:async';

import 'package:maplibre_gl_native/src/location/device_location.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

final class FakeBackend implements LocationBackend {
  final calls = <String>[];
  var permitted = true;
  void Function(UserLocation)? onLocation;
  void Function(double)? onHeading;
  UserLocation? platformLast;
  Exception? lastKnownError;

  @override
  bool start(LocationRequest request, void Function(UserLocation) onLocation) {
    calls.add('start $request');
    if (!permitted) return false;
    this.onLocation = onLocation;
    return true;
  }

  @override
  void stop() => calls.add('stop');

  @override
  void startCompass(void Function(double) onHeading) {
    calls.add('startCompass');
    this.onHeading = onHeading;
  }

  @override
  void stopCompass() => calls.add('stopCompass');

  @override
  Future<UserLocation?> lastKnown() async {
    if (lastKnownError case final error?) throw error;
    return platformLast;
  }
}

final class FakeTimer implements Timer {
  FakeTimer(this.duration, this.callback);

  final Duration duration;
  final void Function() callback;
  var _active = true;

  void fire() {
    _active = false;
    callback();
  }

  @override
  void cancel() => _active = false;

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;
}

UserLocation fix(double latitude, {double? bearing}) => UserLocation(
  position: LatLng(latitude, 9),
  altitude: null,
  bearing: bearing,
  speed: null,
  horizontalAccuracy: null,
  verticalAccuracy: null,
  timestamp: DateTime(2026),
  heading: null,
);
