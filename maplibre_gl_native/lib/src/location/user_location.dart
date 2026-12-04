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
  });

  /// Reports a location shown by the puck, as `onUserLocationUpdated`.
  final void Function(UserLocation location) onLocation;

  /// Reports a new tracking mode, as `onCameraTrackingChanged`.
  final void Function(MyLocationTrackingMode mode) onTrackingChanged;

  /// Reports that a gesture ended tracking, as `onCameraTrackingDismissed`.
  final VoidCallback onTrackingDismissed;

  /// Moves the camera to [location] for [mode], which is not none.
  final void Function(UserLocation location, MyLocationTrackingMode mode)
  follow;

  var _enabled = false;
  var _manualSource = false;
  MyLocationTrackingMode _trackingMode = MyLocationTrackingMode.none;
  MyLocationRenderMode _renderMode = MyLocationRenderMode.normal;
  var _style = const PuckStyle();
  UserLocation? _location;

  /// Whether `myLocationEnabled` is on.
  bool get enabled => _enabled;
  MyLocationTrackingMode get trackingMode => _trackingMode;
  MyLocationRenderMode get renderMode => _renderMode;
  PuckStyle get style => _style;

  /// The location the puck shows, or null when it is hidden.
  UserLocation? get shown => _enabled ? _location : null;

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
      // The location kept while the puck was hidden shows up now.
      if (enabled && _location != null) _report(_location!);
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
    final location = _location = UserLocation(
      position: update.target,
      altitude: update.altitude,
      bearing: update.bearing,
      speed: update.speed,
      horizontalAccuracy: update.horizontalAccuracy,
      verticalAccuracy: update.verticalAccuracy,
      timestamp: update.timestamp ?? DateTime.now(),
      heading: null,
    );
    if (!_enabled) return;
    _report(location);
    notifyListeners();
  }

  void _report(UserLocation location) {
    onLocation(location);
    if (_trackingMode != MyLocationTrackingMode.none) {
      follow(location, _trackingMode);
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
    final location = shown;
    if (location != null && mode != MyLocationTrackingMode.none) {
      follow(location, mode);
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
