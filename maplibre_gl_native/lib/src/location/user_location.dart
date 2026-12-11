import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

/// The colors and parts of the puck, read from `MyLocationStyle.toJson()`.
/// Null colors keep the engine's own look.
@immutable
final class PuckStyle {
  const PuckStyle({
    this.fillColor,
    this.bearingColor,
    this.accuracyColor,
    this.accuracyCircleEnabled = true,
    this.pulseEnabled = false,
    this.pulseColor,
  });

  factory PuckStyle.fromJson(Map<dynamic, dynamic> json) {
    Color? color(String key) => switch (json[key]) {
      final int value => Color(value),
      _ => null,
    };
    return PuckStyle(
      fillColor: color('fillColor'),
      bearingColor: color('bearingColor'),
      accuracyColor: color('accuracyColor'),
      accuracyCircleEnabled: json['accuracyCircleEnabled'] as bool? ?? true,
      // Off unless asked for, as on Android.
      pulseEnabled: json['pulseEnabled'] as bool? ?? false,
      pulseColor: color('pulseColor'),
    );
  }

  final Color? fillColor;
  final Color? bearingColor;
  final Color? accuracyColor;
  final bool accuracyCircleEnabled;
  final bool pulseEnabled;
  final Color? pulseColor;

  @override
  bool operator ==(Object other) =>
      other is PuckStyle &&
      other.fillColor == fillColor &&
      other.bearingColor == bearingColor &&
      other.accuracyColor == accuracyColor &&
      other.accuracyCircleEnabled == accuracyCircleEnabled &&
      other.pulseEnabled == pulseEnabled &&
      other.pulseColor == pulseColor;

  @override
  int get hashCode => Object.hash(
    fillColor,
    bearingColor,
    accuracyColor,
    accuracyCircleEnabled,
    pulseEnabled,
    pulseColor,
  );
}

/// The user location of one map, fed by the app through
/// `updateManualLocation`, with the rules and errors of the Android backend.
///
/// The engine has no location of its own: with `PlatformLocationSource`
/// nothing reaches the map, and only a `ManualLocationSource` shows a puck.
final class UserLocationState extends ChangeNotifier {
  UserLocationState({
    required this.onLocation,
    required this.onTrackingChanged,
    required this.onTrackingDismissed,
    required this.follow,
    Duration Function()? clock,
  }) : _clock = clock ?? _stopwatch();

  static Duration Function() _stopwatch() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  /// Each location glides from the one shown before over the time between
  /// the two, a little longer so the puck never stops between steady
  /// updates, as the Android location component does.
  static const _glideMultiplier = 1.1;
  static const _maxGlide = Duration(seconds: 2);

  /// Reports a location shown by the puck, as `onUserLocationUpdated`.
  final void Function(UserLocation location) onLocation;

  /// Reports a new tracking mode, as `onCameraTrackingChanged`.
  final void Function(MyLocationTrackingMode mode) onTrackingChanged;

  /// Reports that a gesture ended tracking, as `onCameraTrackingDismissed`.
  final VoidCallback onTrackingDismissed;

  /// Moves the camera to [location] for [mode], which is not none: at
  /// constant speed over [glide] along with the puck, or with the usual
  /// transition when [glide] is null.
  final void Function(
    UserLocation location,
    MyLocationTrackingMode mode,
    Duration? glide,
  )
  follow;

  final Duration Function() _clock;

  var _enabled = false;
  var _manualSource = false;
  MyLocationTrackingMode _trackingMode = MyLocationTrackingMode.none;
  MyLocationRenderMode _renderMode = MyLocationRenderMode.normal;
  var _style = const PuckStyle();
  UserLocation? _location;

  /// Where the glide toward [_location] starts, null for no glide.
  UserLocation? _from;
  Duration _glideStart = Duration.zero;
  Duration _glide = Duration.zero;

  /// When the last location shown arrived, null while none is shown.
  Duration? _lastShownAt;

  /// Whether `myLocationEnabled` is on.
  bool get enabled => _enabled;
  MyLocationTrackingMode get trackingMode => _trackingMode;
  MyLocationRenderMode get renderMode => _renderMode;
  PuckStyle get style => _style;

  /// The location the puck shows now, on its way to the last one pushed,
  /// or null when it is hidden.
  UserLocation? get shown => _enabled ? _at(_clock()) : null;

  /// Whether the puck is still on its way to the last location pushed.
  bool get gliding =>
      _enabled && _from != null && _clock() < _glideStart + _glide;

  UserLocation? _at(Duration now) {
    final to = _location;
    final from = _from;
    if (to == null || from == null || _glide == Duration.zero) return to;
    final t = (now - _glideStart).inMicroseconds / _glide.inMicroseconds;
    return t >= 1 ? to : _lerp(from, to, t);
  }

  /// Applies the location keys of a maplibre_gl options map, at creation
  /// and on every update.
  void applyOptions(Map<String, dynamic> options) {
    var changed = false;
    if (options['locationSource'] case final String source) {
      _manualSource = source == 'manual';
    }
    if (options['myLocationRenderMode'] case final int index) {
      final mode = MyLocationRenderMode.values[index];
      changed |= mode != _renderMode;
      _renderMode = mode;
    }
    if (options['myLocationStyle'] case final Map<dynamic, dynamic> json) {
      final style = PuckStyle.fromJson(json);
      changed |= style != _style;
      _style = style;
    }
    if (options['myLocationEnabled'] case final bool enabled
        when enabled != _enabled) {
      _enabled = enabled;
      changed = true;
      _from = null;
      _lastShownAt = null;
      // The location kept while the puck was hidden shows up now, in place.
      if (enabled && _location != null) {
        _lastShownAt = _clock();
        _report(_location!, Duration.zero);
      }
    }
    if (changed) notifyListeners();
    if (options['myLocationTrackingMode'] case final int index) {
      setTrackingMode(MyLocationTrackingMode.values[index]);
    }
  }

  /// `updateManualLocation`: keeps [update], and shows and reports it while
  /// `myLocationEnabled` is on.
  void setManual(ManualLocationUpdate update) {
    if (!_manualSource) {
      throw PlatformException(
        code: 'MANUAL_LOCATION_SOURCE_DISABLED',
        message:
            'Manual locations require locationSource: ManualLocationSource().',
      );
    }
    final location = UserLocation(
      position: update.target,
      altitude: update.altitude,
      bearing: update.bearing,
      speed: update.speed,
      horizontalAccuracy: update.horizontalAccuracy,
      verticalAccuracy: update.verticalAccuracy,
      timestamp: update.timestamp ?? DateTime.now(),
      heading: null,
    );
    if (!_enabled) {
      _location = location;
      return;
    }
    final target = _location;
    if (target != null &&
        _lastShownAt != null &&
        target.position == location.position &&
        target.bearing == location.bearing) {
      // The same place again, with other details such as the accuracy: the
      // puck and the camera keep going, only the details change.
      _location = location;
      if (_from case final from?) _from = _withDetailsOf(from, location);
      onLocation(location);
      notifyListeners();
      return;
    }
    final now = _clock();
    final last = _lastShownAt;
    _from = _at(now);
    _location = location;
    _glideStart = now;
    _glide = last == null ? Duration.zero : _glideFor(now - last);
    _lastShownAt = now;
    _report(location, _glide);
    notifyListeners();
  }

  static Duration _glideFor(Duration interval) {
    final glide = interval * _glideMultiplier;
    return glide > _maxGlide ? _maxGlide : glide;
  }

  void _report(UserLocation location, Duration glide) {
    onLocation(location);
    if (_trackingMode != MyLocationTrackingMode.none) {
      follow(location, _trackingMode, glide);
    }
  }

  /// `requestMyLocationLatLng`, with the errors of Android.
  LatLng lastLatLng() {
    if (!_enabled || !_manualSource) {
      throw PlatformException(
        code: 'LOCATION_DISABLED',
        message: 'Location is disabled or location component is unavailable',
      );
    }
    final location = _location;
    if (location == null) {
      throw PlatformException(
        code: 'LOCATION_UNAVAILABLE',
        message: 'Last location is not available',
      );
    }
    return location.position;
  }

  /// Sets the tracking mode, reports it, and moves the camera to the shown
  /// location when it tracks.
  void setTrackingMode(MyLocationTrackingMode mode) {
    if (mode == _trackingMode) return;
    _trackingMode = mode;
    onTrackingChanged(mode);
    final location = _enabled ? _location : null;
    if (location != null && mode != MyLocationTrackingMode.none) {
      follow(location, mode, null);
    }
    notifyListeners();
  }

  /// A gesture moved the camera: tracking ends, as on Android.
  void onGesture() {
    if (_trackingMode == MyLocationTrackingMode.none) return;
    _trackingMode = MyLocationTrackingMode.none;
    onTrackingDismissed();
    onTrackingChanged(MyLocationTrackingMode.none);
    notifyListeners();
  }
}

/// [from] moved toward [to] by [t], from 0 to 1, along the shortest way
/// in longitude and bearing. Everything else is the one of [to].
UserLocation _lerp(UserLocation from, UserLocation to, double t) {
  double lerp(double a, double b) => a + (b - a) * t;
  double turn(double a, double b) => a + ((b - a + 540) % 360 - 180) * t;
  final a = from.position;
  final b = to.position;
  final longitude = turn(a.longitude, b.longitude);
  return UserLocation(
    position: LatLng(
      lerp(a.latitude, b.latitude),
      (longitude + 540) % 360 - 180,
    ),
    altitude: to.altitude,
    bearing: switch ((from.bearing, to.bearing)) {
      (final double a?, final double b?) => (turn(a, b) + 360) % 360,
      (_, final b) => b,
    },
    speed: to.speed,
    horizontalAccuracy: switch ((
      from.horizontalAccuracy,
      to.horizontalAccuracy,
    )) {
      (final double a?, final double b?) => lerp(a, b),
      (_, final b) => b,
    },
    verticalAccuracy: to.verticalAccuracy,
    timestamp: to.timestamp,
    heading: to.heading,
  );
}

/// [location] with the details of [other] but its own position and bearing.
UserLocation _withDetailsOf(UserLocation location, UserLocation other) =>
    UserLocation(
      position: location.position,
      altitude: other.altitude,
      bearing: location.bearing,
      speed: other.speed,
      horizontalAccuracy: other.horizontalAccuracy,
      verticalAccuracy: other.verticalAccuracy,
      timestamp: other.timestamp,
      heading: other.heading,
    );
