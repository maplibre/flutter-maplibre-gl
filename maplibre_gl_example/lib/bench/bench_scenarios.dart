/// Benchmark scenarios.
///
/// Every scenario is deterministic (fixed camera choreography, seeded data)
/// and only uses the public `MapLibreMapController` API, so the same code
/// runs on both backends.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:maplibre_gl/maplibre_gl.dart';

import 'bench_config.dart';
import 'bench_recorder.dart';

/// Everything a scenario needs to drive the map and record results.
class BenchContext {
  BenchContext({
    required this.controller,
    required this.recorder,
    required this.config,
    required this.size,
    required this.idleEvents,
    this.resetMapStats,
    this.readMapStats,
  });

  final MapLibreMapController controller;
  final BenchRecorder recorder;
  final BenchConfig config;

  /// Logical size of the map viewport.
  final Size size;

  /// One event per `onMapIdle`.
  final Stream<void> idleEvents;

  /// Map renderer frame counters, on backends that expose them (FFI only).
  final void Function()? resetMapStats;
  final Map<String, dynamic> Function()? readMapStats;

  Offset get center => Offset(size.width / 2, size.height / 2);

  /// Runs [body] as a named phase: wall time, process CPU time and the map
  /// renderer counters are attached to it.
  Future<void> phase(String name, Future<void> Function() body) async {
    resetMapStats?.call();
    final phase = recorder.startPhase(name);
    await body();
    recorder.endPhase(phase, mapStats: readMapStats?.call());
  }

  /// Waits for the next `onMapIdle`, returning false on timeout.
  Future<bool> nextIdle({Duration timeout = const Duration(seconds: 15)}) =>
      idleEvents.first
          .then((_) => true)
          .timeout(timeout, onTimeout: () => false);

  Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));
}

typedef BenchScenario = Future<void> Function(BenchContext ctx);

final Map<String, BenchScenario> benchScenarios = <String, BenchScenario>{
  'style_load': _styleLoad,
  'geojson_20k': _geojson20k,
  'live_2000': _live2000,
  'query': _query,
  'camera': _camera,
  'camera_ui_load': _cameraUiLoad,
};

const LatLng _milan = LatLng(45.4642, 9.19);

/// Time to style loaded: the marks (mapCreated, styleLoaded, firstIdle) are
/// recorded by the bench shell; this scenario only waits for the first idle.
Future<void> _styleLoad(BenchContext ctx) async {
  await ctx.phase('idle_wait', () async {
    final deadline = DateTime.now().add(const Duration(seconds: 60));
    while (!ctx.recorder.marks.containsKey('firstIdle') &&
        DateTime.now().isBefore(deadline)) {
      await ctx.wait(50);
    }
  });
}

/// `setGeoJsonSource` with 20 000 points, five times with two alternating
/// data sets. Records how long the call takes to return and how long until
/// the map is idle again with the new data drawn.
Future<void> _geojson20k(BenchContext ctx) async {
  await ctx.controller.moveCamera(CameraUpdate.newLatLngZoom(_milan, 10));
  await _addBenchLayer(ctx);
  await ctx.nextIdle(timeout: const Duration(seconds: 5));
  final sets = [
    _pointCollection(20000, spreadDeg: 0.6, seed: 42),
    _pointCollection(20000, spreadDeg: 0.6, seed: 7),
  ];
  await ctx.phase('set_20k', () async {
    for (var i = 0; i < 5; i++) {
      final idle = ctx.nextIdle();
      final clock = Stopwatch()..start();
      await ctx.controller.setGeoJsonSource(_benchSourceId, sets[i % 2]);
      ctx.recorder.recordLatency('set_call', clock.elapsedMicroseconds);
      final settled = await idle;
      if (settled) {
        ctx.recorder.recordLatency('set_to_idle', clock.elapsedMicroseconds);
      }
      await ctx.wait(1000);
    }
  });
}

/// Live data: rewrites the positions of 2000 points as fast as the backend
/// accepts them (each call awaited, no target rate), for one step. Records
/// updates per second, the call latency, and the Flutter frames meanwhile.
Future<void> _live2000(BenchContext ctx) async {
  await ctx.controller.moveCamera(CameraUpdate.newLatLngZoom(_milan, 12));
  await _addBenchLayer(ctx);
  await ctx.nextIdle(timeout: const Duration(seconds: 5));
  final bases = _pointGrid(2000, spreadDeg: 0.18);
  await ctx.phase('live_2000', () async {
    final phaseClock = Stopwatch()..start();
    final total = Duration(seconds: ctx.config.stepSeconds);
    var updates = 0;
    while (phaseClock.elapsed < total) {
      final angle = phaseClock.elapsedMilliseconds / 1000 * 2 * math.pi;
      // Built inside the loop, as an app tracking live positions would.
      final data = _orbitedCollection(bases, angle);
      final callClock = Stopwatch()..start();
      await ctx.controller.setGeoJsonSource(_benchSourceId, data);
      ctx.recorder.recordLatency('update', callClock.elapsedMicroseconds);
      updates++;
    }
    ctx.recorder.count(
      'updates_per_s',
      updates / phaseClock.elapsedMicroseconds * 1e6,
    );
  });
}

/// `queryRenderedFeatures` on 1000 drawn circles: 300 point queries on a
/// fixed grid of screen positions, then 100 queries over the whole viewport.
Future<void> _query(BenchContext ctx) async {
  await ctx.controller.moveCamera(CameraUpdate.newLatLngZoom(_milan, 11));
  await _addBenchLayer(ctx);
  await ctx.controller.setGeoJsonSource(
    _benchSourceId,
    _pointCollection(1000, spreadDeg: 0.25, seed: 42),
  );
  await ctx.nextIdle(timeout: const Duration(seconds: 5));
  await ctx.wait(1000);

  var hits = 0;
  await ctx.phase('query_point', () async {
    for (var i = 0; i < 300; i++) {
      final point = math.Point<double>(
        ctx.size.width * (0.1 + 0.8 * (i % 20) / 19),
        ctx.size.height * (0.1 + 0.8 * (i ~/ 20) / 14),
      );
      final clock = Stopwatch()..start();
      final found = await ctx.controller.queryRenderedFeatures(point, [
        _benchLayerId,
      ], null);
      ctx.recorder.recordLatency('point', clock.elapsedMicroseconds);
      hits += found.length;
    }
  });
  ctx.recorder.count('point_hits', hits);

  var rectFeatures = 0;
  await ctx.phase('query_rect', () async {
    for (var i = 0; i < 100; i++) {
      final clock = Stopwatch()..start();
      final found = await ctx.controller.queryRenderedFeaturesInRect(
        Offset.zero & ctx.size,
        [_benchLayerId],
        null,
      );
      ctx.recorder.recordLatency('rect', clock.elapsedMicroseconds);
      rectFeatures = found.length;
    }
  });
  ctx.recorder.count('rect_features', rectFeatures);
}

// Nearby cities around Milan, flown to at zoom 12.
const List<LatLng> _flyLegs = [
  LatLng(45.0703, 7.6869), // Turin
  LatLng(44.4056, 8.9463), // Genoa
  LatLng(44.4949, 11.3426), // Bologna
  LatLng(45.4642, 9.19), // Milan
];

/// Camera animation: four `animateCamera` flights between cities, then a
/// full turn of the bearing in place, each with a fixed wall-clock budget so
/// that the completion semantics of the backends do not change the phase.
Future<void> _camera(BenchContext ctx) => _cameraPhases(ctx, uiLoad: false);

/// The orbit of [_camera] while the UI isolate is busy for 12 ms of every
/// 16, as an app doing heavy Dart work would be.
Future<void> _cameraUiLoad(BenchContext ctx) =>
    _cameraPhases(ctx, uiLoad: true);

Future<void> _cameraPhases(BenchContext ctx, {required bool uiLoad}) async {
  await ctx.controller.moveCamera(CameraUpdate.newLatLngZoom(_milan, 12));
  await ctx.nextIdle(timeout: const Duration(seconds: 5));
  await ctx.wait(1000);
  if (!uiLoad) {
    await ctx.phase('fly', () async {
      for (final target in _flyLegs) {
        unawaited(
          ctx.controller.animateCamera(
            CameraUpdate.newLatLngZoom(target, 12),
            duration: const Duration(milliseconds: 4000),
          ),
        );
        await ctx.wait(4500);
      }
    });
    await ctx.nextIdle();
    await ctx.wait(1000);
  }
  Timer? load;
  if (uiLoad) {
    load = Timer.periodic(const Duration(milliseconds: 16), (_) {
      final watch = Stopwatch()..start();
      while (watch.elapsedMilliseconds < 12) {}
    });
  }
  final turn = Duration(seconds: ctx.config.stepSeconds);
  await ctx.phase(uiLoad ? 'orbit_ui_load' : 'orbit', () async {
    // Two half turns: a single update to 360 degrees would be a no-op.
    for (final bearing in const [180.0, 359.0]) {
      unawaited(
        ctx.controller.animateCamera(
          CameraUpdate.newCameraPosition(
            CameraPosition(target: _milan, zoom: 13, bearing: bearing),
          ),
          duration: turn ~/ 2,
        ),
      );
      await Future<void>.delayed(turn ~/ 2);
    }
  });
  load?.cancel();
}

// --- Shared helpers ----------------------------------------------------------

const String _benchSourceId = 'bench-source';
const String _benchLayerId = 'bench-circles';

Future<void> _addBenchLayer(BenchContext ctx) async {
  await ctx.controller.addGeoJsonSource(_benchSourceId, _emptyCollection());
  await ctx.controller.addCircleLayer(
    _benchSourceId,
    _benchLayerId,
    const CircleLayerProperties(
      circleRadius: 4.0,
      circleColor: '#e74c3c',
      circleOpacity: 0.85,
      circleStrokeWidth: 1.0,
      circleStrokeColor: '#ffffff',
    ),
  );
}

Map<String, dynamic> _emptyCollection() => <String, dynamic>{
  'type': 'FeatureCollection',
  'features': const <Object>[],
};

/// N seeded random points around Milan.
Map<String, dynamic> _pointCollection(
  int n, {
  required double spreadDeg,
  required int seed,
}) {
  final random = math.Random(seed);
  return <String, dynamic>{
    'type': 'FeatureCollection',
    'features': [
      for (var i = 0; i < n; i++)
        <String, dynamic>{
          'type': 'Feature',
          'id': i,
          'properties': <String, dynamic>{'i': i},
          'geometry': <String, dynamic>{
            'type': 'Point',
            'coordinates': [
              _milan.longitude + (random.nextDouble() - 0.5) * 2 * spreadDeg,
              _milan.latitude + (random.nextDouble() - 0.5) * spreadDeg,
            ],
          },
        },
    ],
  };
}

/// Deterministic base positions reused by every live update.
List<Offset> _pointGrid(int n, {required double spreadDeg}) {
  final random = math.Random(1337);
  return [
    for (var i = 0; i < n; i++)
      Offset(
        _milan.longitude + (random.nextDouble() - 0.5) * 2 * spreadDeg,
        _milan.latitude + (random.nextDouble() - 0.5) * spreadDeg,
      ),
  ];
}

/// The bases moved around their anchor by [angle].
Map<String, dynamic> _orbitedCollection(List<Offset> bases, double angle) {
  const radius = 0.0012;
  return <String, dynamic>{
    'type': 'FeatureCollection',
    'features': [
      for (var i = 0; i < bases.length; i++)
        <String, dynamic>{
          'type': 'Feature',
          'id': i,
          'properties': <String, dynamic>{'i': i},
          'geometry': <String, dynamic>{
            'type': 'Point',
            'coordinates': [
              bases[i].dx + radius * math.cos(angle + i),
              bases[i].dy + radius * math.sin(angle + i),
            ],
          },
        },
    ],
  };
}
