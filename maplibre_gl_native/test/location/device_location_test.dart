import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/location/device_location.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

import 'fakes.dart';

void main() {
  late FakeBackend backend;
  late List<FakeTimer> timers;
  late DeviceLocation location;

  setUp(() {
    backend = FakeBackend();
    timers = [];
    location = DeviceLocation(
      backend,
      timer: (duration, callback) =>
          _add(timers, FakeTimer(duration, callback)),
    );
  });

  FakeTimer pending() => timers.lastWhere((t) => t.isActive);

  group('LocationRequest', () {
    test('reads the Android and iOS lists of LocationEnginePlatforms', () {
      expect(
        LocationRequest.fromOptions(
          const LocationEnginePlatforms.android(
            enableHighAccuracy: true,
            interval: 500,
            displacement: 3,
          ).toList(targetPlatform: TargetPlatform.android),
          platform: TargetPlatform.android,
        ),
        const LocationRequest(
          priority: LocationPriority.highAccuracy,
          interval: Duration(milliseconds: 500),
          displacement: 3,
        ),
      );
      expect(
        LocationRequest.fromOptions(
          const LocationEnginePlatforms.iOS(
            enableHighAccuracy: true,
            displacement: 2,
            intervalMs: 10000,
            pulseWindowMs: 3000,
          ).toList(targetPlatform: TargetPlatform.iOS),
          platform: TargetPlatform.iOS,
        ),
        const LocationRequest(
          priority: LocationPriority.highAccuracy,
          displacement: 2,
          pulseInterval: Duration(seconds: 10),
          pulseWindow: Duration(seconds: 3),
        ),
      );
    });

    test('gives the defaults for an empty or unknown list', () {
      expect(LocationRequest.fromOptions(null), const LocationRequest());
      expect(
        LocationRequest.fromOptions(const [], platform: TargetPlatform.macOS),
        const LocationRequest(),
      );
      expect(
        LocationRequest.fromOptions(const [
          1,
          2,
          3,
        ], platform: TargetPlatform.iOS),
        const LocationRequest(),
      );
    });

    test('merges to the settings that serve every map', () {
      expect(
        LocationRequest.merge(const [
          LocationRequest(
            interval: Duration(seconds: 5),
            displacement: 1,
            pulseInterval: Duration(seconds: 20),
            pulseWindow: Duration(seconds: 2),
          ),
          LocationRequest(
            priority: LocationPriority.highAccuracy,
            interval: Duration(seconds: 2),
            displacement: 4,
            pulseInterval: Duration(seconds: 10),
            pulseWindow: Duration(seconds: 3),
          ),
        ]),
        const LocationRequest(
          priority: LocationPriority.highAccuracy,
          interval: Duration(seconds: 2),
          displacement: 1,
          pulseInterval: Duration(seconds: 10),
          pulseWindow: Duration(seconds: 3),
        ),
      );
      expect(
        LocationRequest.merge(const [
          LocationRequest(pulseInterval: Duration(seconds: 10)),
          LocationRequest(),
        ]).pulsed,
        isFalse,
      );
    });
  });

  group('DeviceLocation', () {
    test('runs from the first subscription to the last', () {
      final a = location.subscribe(
        request: const LocationRequest(),
        onLocation: (_) {},
      );
      final b = location.subscribe(
        request: const LocationRequest(),
        onLocation: (_) {},
      );
      expect(backend.calls, ['start ${const LocationRequest()}']);
      a.cancel();
      expect(backend.calls, hasLength(1));
      b.cancel();
      expect(backend.calls.last, 'stop');
      expect(location.running, isFalse);
    });

    test('restarts with the merged settings when a map changes them', () {
      location.subscribe(request: const LocationRequest(), onLocation: (_) {});
      final b = location.subscribe(
        request: const LocationRequest(),
        onLocation: (_) {},
      );
      const accurate = LocationRequest(priority: LocationPriority.highAccuracy);
      b.update(request: accurate);
      expect(backend.calls.last, 'start $accurate');
      b.cancel();
      expect(backend.calls.last, 'start ${const LocationRequest()}');
    });

    test('sends each location to the maps that are not paused', () {
      final a = <double>[];
      final b = <double>[];
      location.subscribe(
        request: const LocationRequest(),
        onLocation: (l) => a.add(l.position.latitude),
      );
      final second = location.subscribe(
        request: const LocationRequest(),
        onLocation: (l) => b.add(l.position.latitude),
      );
      backend.onLocation!(fix(1));
      second.paused = true;
      backend.onLocation!(fix(2));
      expect(a, [1, 2]);
      expect(b, [1]);
      expect(location.last?.position.latitude, 2);
    });

    test('stops while every map is paused or the app is hidden', () {
      final a = location.subscribe(
        request: const LocationRequest(),
        onLocation: (_) {},
      );
      a.paused = true;
      expect(backend.calls.last, 'stop');
      a.paused = false;
      expect(backend.calls.last, startsWith('start'));
      location.foreground = false;
      expect(backend.calls.last, 'stop');
      location.foreground = true;
      expect(backend.calls.last, startsWith('start'));
    });

    test('tries again when a map asks again, as Android checks its '
        'permission', () {
      backend.permitted = false;
      final a = location.subscribe(
        request: const LocationRequest(),
        onLocation: (_) {},
      );
      expect(location.running, isFalse);
      backend.permitted = true;
      a.update();
      expect(location.running, isTrue);
      expect(backend.calls, hasLength(2));
    });

    test('runs the compass while a map needs it', () {
      final headings = <double>[];
      final a = location.subscribe(
        request: const LocationRequest(),
        onLocation: (_) {},
        onHeading: headings.add,
      );
      expect(backend.calls, isNot(contains('startCompass')));
      a.update(compass: true);
      expect(backend.calls.last, 'startCompass');
      backend.onHeading!(90);
      expect(headings, [90]);
      expect(location.heading, 90);
      a.update(compass: false);
      expect(backend.calls.last, 'stopCompass');
    });

    test('stops the compass with the updates', () {
      location
          .subscribe(
            request: const LocationRequest(),
            onLocation: (_) {},
            compass: true,
          )
          .cancel();
      expect(backend.calls, [
        'start ${const LocationRequest()}',
        'startCompass',
        'stop',
        'stopCompass',
      ]);
    });

    test('pulses as iOS does', () {
      const pulsed = LocationRequest(
        pulseInterval: Duration(seconds: 10),
        pulseWindow: Duration(seconds: 3),
      );
      final a = location.subscribe(request: pulsed, onLocation: (_) {});
      expect(backend.calls, ['start $pulsed']);
      expect(pending().duration, const Duration(seconds: 3));
      pending().fire();
      expect(backend.calls.last, 'stop');
      expect(location.running, isTrue);
      expect(pending().duration, const Duration(seconds: 7));
      pending().fire();
      expect(backend.calls.last, 'start $pulsed');
      a.cancel();
      expect(timers.where((t) => t.isActive), isEmpty);
    });

    test('turns continuous when a map wants continuous updates', () {
      const pulsed = LocationRequest(
        pulseInterval: Duration(seconds: 10),
        pulseWindow: Duration(seconds: 3),
      );
      location.subscribe(request: pulsed, onLocation: (_) {});
      pending().fire();
      location.subscribe(request: const LocationRequest(), onLocation: (_) {});
      expect(backend.calls.last, 'start ${const LocationRequest()}');
      expect(timers.where((t) => t.isActive), isEmpty);
    });

    test('lastKnown prefers the last update to the platform', () async {
      backend.platformLast = fix(5);
      expect((await location.lastKnown())?.position.latitude, 5);
      location.subscribe(request: const LocationRequest(), onLocation: (_) {});
      backend.onLocation!(fix(6));
      expect((await location.lastKnown())?.position.latitude, 6);
    });

    test('nothing starts without location services', () {
      final none = DeviceLocation(const NoLocationBackend());
      none.subscribe(request: const LocationRequest(), onLocation: (_) {});
      expect(none.running, isFalse);
    });

    test('a map that subscribes or resumes gets the last location at once', () {
      final device = location;
      final first = <UserLocation>[];
      final second = <UserLocation>[];
      device.subscribe(request: const LocationRequest(), onLocation: first.add);
      backend.onLocation!(fix(1));

      final subscription = device.subscribe(
        request: const LocationRequest(),
        onLocation: second.add,
      );
      expect(second.map((l) => l.position.latitude), [1]);

      subscription.paused = true;
      subscription.paused = false;
      expect(second.map((l) => l.position.latitude), [1, 1]);
      expect(first.map((l) => l.position.latitude), [1]);
    });

    test('a map gets no old location while the updates are off', () {
      final device = location;
      final first = device.subscribe(
        request: const LocationRequest(),
        onLocation: (_) {},
      );
      backend.onLocation!(fix(1));
      first.cancel();

      backend.permitted = false;
      final updates = <UserLocation>[];
      device.subscribe(
        request: const LocationRequest(),
        onLocation: updates.add,
      );
      expect(updates, isEmpty);
    });
  });
}

FakeTimer _add(List<FakeTimer> timers, FakeTimer timer) {
  timers.add(timer);
  return timer;
}
