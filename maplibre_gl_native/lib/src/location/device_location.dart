import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

/// The location settings that one map asks for, read from the
/// `locationEngineProperties` that `LocationEnginePlatforms.toList` writes.
@immutable
final class LocationRequest {
  const LocationRequest({
    this.priority = LocationPriority.balanced,
    this.interval = const Duration(seconds: 1),
    this.displacement = 0,
    this.pulseInterval = Duration.zero,
    this.pulseWindow = const Duration(seconds: 5),
  });

  /// Reads `[interval, priority, displacement]` on Android and
  /// `[enableHighAccuracy, displacement, intervalMs, pulseWindowMs]` on iOS,
  /// as the SDK engine does. Any other list gives the defaults.
  factory LocationRequest.fromOptions(
    List<dynamic>? values, {
    TargetPlatform? platform,
  }) {
    if (values == null || values.isEmpty) return const LocationRequest();
    int at(int index) => values[index] as int;
    return switch (platform ?? defaultTargetPlatform) {
      TargetPlatform.android when values.length == 3 => LocationRequest(
        interval: Duration(milliseconds: at(0)),
        priority: LocationPriority.values[at(1)],
        displacement: at(2).toDouble(),
      ),
      TargetPlatform.iOS when values.length == 4 => LocationRequest(
        priority: at(0) == 1
            ? LocationPriority.highAccuracy
            : LocationPriority.balanced,
        displacement: at(1).toDouble(),
        pulseInterval: Duration(milliseconds: at(2)),
        pulseWindow: Duration(milliseconds: at(3)),
      ),
      _ => const LocationRequest(),
    };
  }

  /// The settings that serve every request at once: the most accurate
  /// priority, the shortest interval and displacement, and continuous
  /// updates unless every request asks for pulses.
  factory LocationRequest.merge(Iterable<LocationRequest> requests) {
    final all = requests.toList();
    if (all.isEmpty) return const LocationRequest();
    T least<T>(T Function(LocationRequest) of, int Function(T, T) compare) =>
        all.map(of).reduce((a, b) => compare(a, b) <= 0 ? a : b);
    final continuous = all.any((r) => r.pulseInterval == Duration.zero);
    return LocationRequest(
      priority: least((r) => r.priority, (a, b) => a.index - b.index),
      interval: least((r) => r.interval, (a, b) => a.compareTo(b)),
      displacement: least((r) => r.displacement, (a, b) => a.compareTo(b)),
      pulseInterval: continuous
          ? Duration.zero
          : least((r) => r.pulseInterval, (a, b) => a.compareTo(b)),
      pulseWindow: least((r) => r.pulseWindow, (a, b) => b.compareTo(a)),
    );
  }

  final LocationPriority priority;

  /// How often Android sends a location.
  final Duration interval;

  /// How far, in meters, the device moves before the next location.
  final double displacement;

  /// How often the pulses of iOS start, or zero for continuous updates.
  final Duration pulseInterval;

  /// How long each pulse of iOS lasts.
  final Duration pulseWindow;

  /// Whether the updates come in pulses: a window of updates, then none until
  /// the next pulse.
  bool get pulsed =>
      pulseInterval > Duration.zero && pulseWindow < pulseInterval;

  @override
  bool operator ==(Object other) =>
      other is LocationRequest &&
      other.priority == priority &&
      other.interval == interval &&
      other.displacement == displacement &&
      other.pulseInterval == pulseInterval &&
      other.pulseWindow == pulseWindow;

  @override
  int get hashCode =>
      Object.hash(priority, interval, displacement, pulseInterval, pulseWindow);

  @override
  String toString() =>
      'LocationRequest($priority, $interval, ${displacement}m, '
      'pulse $pulseInterval/$pulseWindow)';
}

/// The device's location services, as each platform offers them.
abstract interface class LocationBackend {
  /// Starts the updates with [request], or changes them while they run, and
  /// sends each location to [onLocation]. Returns false when they can't run,
  /// as without the location permission on Android.
  bool start(
    LocationRequest request,
    void Function(UserLocation location) onLocation,
  );

  /// Stops the updates.
  void stop();

  /// Starts the compass, which sends its heading in degrees clockwise from
  /// north to [onHeading]. Does nothing where the device has none.
  void startCompass(void Function(double heading) onHeading);

  /// Stops the compass.
  void stopCompass();

  /// The last location the platform knows, which may be older than the
  /// updates, or null without one. Fails when the platform can't tell.
  Future<UserLocation?> lastKnown();
}

/// A platform without location services: nothing ever starts.
final class NoLocationBackend implements LocationBackend {
  const NoLocationBackend();

  @override
  bool start(LocationRequest request, void Function(UserLocation) _) => false;

  @override
  void stop() {}

  @override
  void startCompass(void Function(double) _) {}

  @override
  void stopCompass() {}

  @override
  Future<UserLocation?> lastKnown() async => null;
}

/// The device location, shared by every map of the app.
///
/// Each map with `myLocationEnabled` and the platform source subscribes. The
/// updates run while one subscription is active, with the settings that serve
/// all of them, and stop with the last one, while the app is hidden, and
/// while every map is paused, as the location component of Android stops with
/// its activity and its map.
final class DeviceLocation {
  DeviceLocation(
    this._backend, {
    Timer Function(Duration, void Function())? timer,
  }) : _timer = timer ?? Timer.new;

  static DeviceLocation? _instance;

  /// The one of the app, on the platform's location services.
  // A getter, not a constructor: it returns the same instance each time.
  // ignore: prefer_constructors_over_static_methods
  static DeviceLocation get instance => _instance ??= DeviceLocation(
    locationBackend(),
  ).._followLifecycle();

  /// Replaces [instance], for tests.
  @visibleForTesting
  static set instance(DeviceLocation? location) => _instance = location;

  /// The platform's location services. Set by the engine for its platform.
  static LocationBackend Function() locationBackend = NoLocationBackend.new;

  final LocationBackend _backend;
  final Timer Function(Duration, void Function()) _timer;
  final _subscriptions = <LocationSubscription>[];

  var _foreground = true;

  /// The settings the updates run with, null while they don't run.
  LocationRequest? _running;
  var _compassOn = false;

  /// The pulse's next start or end, while the updates come in pulses.
  Timer? _pulse;

  /// Whether the pulse is in its window of updates.
  var _pulseOn = false;

  UserLocation? _last;
  double? _heading;

  /// The last location the updates sent, null before the first one.
  UserLocation? get last => _last;

  /// The last heading of the compass, null before the first one.
  double? get heading => _heading;

  /// Whether the updates run, or wait for the next pulse.
  bool get running => _running != null;

  void _followLifecycle() {
    AppLifecycleListener(
      onHide: () => foreground = false,
      onShow: () => foreground = true,
    );
  }

  /// Whether the app is on screen. The updates stop while it is hidden.
  bool get foreground => _foreground;
  set foreground(bool value) {
    if (value == _foreground) return;
    _foreground = value;
    _update(retry: value);
  }

  /// Subscribes a map, which receives each location in [onLocation] and,
  /// while [compass] is on, each heading in [onHeading].
  LocationSubscription subscribe({
    required LocationRequest request,
    required void Function(UserLocation location) onLocation,
    void Function(double heading)? onHeading,
    bool compass = false,
  }) {
    final subscription = LocationSubscription._(
      this,
      request,
      onLocation,
      onHeading,
      compass,
    );
    _subscriptions.add(subscription);
    _update(retry: true);
    _greet(subscription);
    return subscription;
  }

  /// Sends the last location to a map that starts or resumes while the
  /// updates run, as the platforms show the last known location at once: the
  /// next one may take a while, or never come on a device that stands still.
  void _greet(LocationSubscription subscription) {
    final last = _last;
    if (_running != null && last != null && !subscription._paused) {
      subscription._onLocation(last);
    }
  }

  /// The last location the updates sent, or else the platform's.
  Future<UserLocation?> lastKnown() async => _last ?? _backend.lastKnown();

  Iterable<LocationSubscription> get _active =>
      _subscriptions.where((s) => !s._paused);

  /// Starts, changes or stops the updates and the compass to serve the active
  /// subscriptions. With [retry], updates that could not start try again, as
  /// Android checks its permission each time a map asks for the location.
  void _update({bool retry = false}) {
    final active = _foreground
        ? _active.toList()
        : const <LocationSubscription>[];
    if (active.isEmpty) {
      _stop();
      return;
    }
    final request = LocationRequest.merge(active.map((s) => s._request));
    if (_running == null) {
      if (!retry) return;
      if (!_backend.start(request, _onLocation)) return;
      _running = request;
      _pulseOn = true;
      _schedulePulse();
    } else if (request != _running) {
      final pulsed = _running!.pulsed;
      _running = request;
      if (request.pulsed != pulsed) {
        _pulse?.cancel();
        _pulse = null;
        _pulseOn = true;
      }
      if (_pulseOn && !_backend.start(request, _onLocation)) {
        _stop();
        return;
      }
      if (request.pulsed && _pulse == null) _schedulePulse();
    }
    final compass = active.any((s) => s._compass);
    if (compass && !_compassOn) {
      _compassOn = true;
      _backend.startCompass(_onHeading);
    } else if (!compass && _compassOn) {
      _compassOn = false;
      _backend.stopCompass();
    }
  }

  void _stop() {
    _pulse?.cancel();
    _pulse = null;
    if (_running != null) {
      _running = null;
      _backend.stop();
    }
    if (_compassOn) {
      _compassOn = false;
      _backend.stopCompass();
    }
  }

  /// Ends the current pulse window, or starts the next, as iOS does with
  /// `LocationEnginePlatforms.iOS(intervalMs:)`.
  void _schedulePulse() {
    final request = _running;
    if (request == null || !request.pulsed) return;
    _pulse = _timer(
      _pulseOn
          ? request.pulseWindow
          : request.pulseInterval - request.pulseWindow,
      () {
        _pulse = null;
        final running = _running;
        if (running == null) return;
        _pulseOn = !_pulseOn;
        if (_pulseOn) {
          if (!_backend.start(running, _onLocation)) {
            _stop();
            return;
          }
        } else {
          _backend.stop();
        }
        _schedulePulse();
      },
    );
  }

  void _onLocation(UserLocation location) {
    _last = location;
    for (final subscription in _active.toList()) {
      subscription._onLocation(location);
    }
  }

  void _onHeading(double heading) {
    _heading = heading;
    for (final subscription in _active.toList()) {
      if (subscription._compass) subscription._onHeading?.call(heading);
    }
  }
}

/// A map's subscription to the [DeviceLocation].
final class LocationSubscription {
  LocationSubscription._(
    this._owner,
    this._request,
    this._onLocation,
    this._onHeading,
    this._compass,
  );

  final DeviceLocation _owner;
  LocationRequest _request;
  final void Function(UserLocation) _onLocation;
  final void Function(double)? _onHeading;
  bool _compass;
  var _paused = false;
  var _cancelled = false;

  /// Changes the settings the map asks for, and whether it needs the compass.
  /// The updates also try to start again if they could not before.
  void update({LocationRequest? request, bool? compass}) {
    if (_cancelled) return;
    _request = request ?? _request;
    _compass = compass ?? _compass;
    _owner._update(retry: true);
  }

  /// Whether the map is paused: a paused map receives nothing, and the
  /// updates stop once every map is paused.
  bool get paused => _paused;
  set paused(bool value) {
    if (_cancelled || value == _paused) return;
    _paused = value;
    _owner._update(retry: !value);
    if (!value) _owner._greet(this);
  }

  /// Ends the subscription.
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _owner._subscriptions.remove(this);
    _owner._update();
  }
}
