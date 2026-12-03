// The run protocol goes to logcat through print: debugPrint throttles it.
// ignore_for_file: avoid_print

/// Benchmark entrypoint: runs ONE scenario on the backend chosen at build
/// time, exports the measurements to logcat, then idles until the
/// orchestrator stops the app.
///
/// The backend is a build flag, so the SDK and FFI runs share all the Dart
/// code below:
///
/// ```sh
/// flutter build apk --profile -t lib/main_bench.dart --dart-define=FFI=true
/// adb shell am start -n org.maplibre.example/io.flutter.embedding.android.FlutterActivity \
///   --es route '/bench?scenario=camera&run=manual'
/// ```
///
/// tool/bench/run_bench.dart builds both APKs and drives the whole matrix;
/// tool/bench/RESULTS.md has the latest numbers.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:maplibre_gl_native/maplibre_gl_native.dart';
import 'package:material_ui/material_ui.dart';

import 'bench/bench_config.dart';
import 'bench/bench_recorder.dart';
import 'bench/bench_scenarios.dart';
import 'shared/tile_client_identity.dart';

Future<void> main() async {
  final config = BenchConfig.fromRoute(
    PlatformDispatcher.instance.defaultRouteName,
  );
  final recorder = BenchRecorder()..mark('main');
  await runZonedGuarded(
    () async {
      WidgetsFlutterBinding.ensureInitialized();
      if (benchUsesFfi) {
        final pacing = config.pacing;
        MapLibreGlNative.use(
          pacing: pacing == null
              ? FramePacing.dartDemand
              : FramePacing.values.byName(pacing),
        );
      }
      await configureTileClientIdentity();
      // Network cut before the style loads: measured runs are served from
      // the cache that the warm-up pass filled. Both backends use the same
      // database file, so one warm-up serves both.
      await setOffline(config.offline);
      runApp(BenchApp(config, recorder));
    },
    (error, stackTrace) {
      // The orchestrator waits for this line; a crash must not hang it.
      print('BENCH_DONE:${config.runId}:error:$error');
      debugPrint('$stackTrace');
    },
  );
}

class BenchApp extends StatelessWidget {
  const BenchApp(this.config, this.recorder, {super.key});

  final BenchConfig config;
  final BenchRecorder recorder;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    home: BenchShell(config, recorder),
  );
}

class BenchShell extends StatefulWidget {
  const BenchShell(this.config, this.recorder, {super.key});

  final BenchConfig config;
  final BenchRecorder recorder;

  @override
  State<BenchShell> createState() => _BenchShellState();
}

class _BenchShellState extends State<BenchShell> {
  final StreamController<void> _idle = StreamController<void>.broadcast();
  late MapLibreMapController _controller;
  String _status = 'waiting for map';
  bool _started = false;

  BenchConfig get config => widget.config;
  BenchRecorder get _recorder => widget.recorder;

  @override
  void initState() {
    super.initState();
    _recorder
      ..start()
      ..mark('appInit');
  }

  @override
  void dispose() {
    unawaited(_idle.close());
    _recorder.stop();
    super.dispose();
  }

  void _onMapCreated(MapLibreMapController controller) {
    _controller = controller;
    _recorder.mark('mapCreated');
    setState(() => _status = 'map created');
    unawaited(_probeLayers(controller));
  }

  /// Polls the style's layers until there are some, on both backends.
  ///
  /// The FFI backend can drop the style-loaded event when the style comes
  /// from the cache quickly, so `onStyleLoadedCallback` never fires. The
  /// probe gives every run a common "style ready" mark and a fallback start.
  Future<void> _probeLayers(MapLibreMapController controller) async {
    final deadline = DateTime.now().add(const Duration(seconds: 60));
    while (mounted && DateTime.now().isBefore(deadline)) {
      try {
        if ((await controller.getLayerIds()).isNotEmpty) break;
      } on Object {
        // Not ready yet.
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    _recorder.mark('layersReady');
    // Give the callback a moment, then start without it.
    await Future<void>.delayed(const Duration(seconds: 3));
    if (!_started) {
      _recorder.count('styleLoadedCallbackMissed', 1);
      _start();
    }
  }

  void _onStyleLoaded() {
    if (_recorder.marks.containsKey('styleLoaded')) return;
    _recorder.mark('styleLoaded');
    final age = BenchRecorder.processAgeMs();
    if (age != null) _recorder.count('styleLoaded_since_process_ms', age);
    _start();
  }

  void _start() {
    if (_started) return;
    _started = true;
    setState(() => _status = 'style loaded');
    unawaited(_run());
  }

  void _onMapIdle() {
    _recorder.marks.putIfAbsent('firstIdle', () => _recorder.nowUs);
    _idle.add(null);
  }

  Future<void> _run() async {
    final viewportSize = MediaQuery.sizeOf(context);
    final scenario = benchScenarios[config.scenario];
    setState(() => _status = 'running ${config.scenario}');
    var outcome = 'ok';
    try {
      if (scenario == null) {
        throw ArgumentError('unknown scenario "${config.scenario}"');
      }
      // Every scenario starts on a settled, fully loaded map, except the one
      // that measures the loading itself.
      if (config.scenario != 'style_load') {
        await _waitForFirstIdle(const Duration(seconds: 45));
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      await scenario(
        BenchContext(
          controller: _controller,
          recorder: _recorder,
          config: config,
          size: viewportSize,
          idleEvents: _idle.stream,
          resetMapStats: benchUsesFfi ? _resetFfiStats : null,
          readMapStats: benchUsesFfi ? _readFfiStats : null,
        ),
      );
    } on Object catch (error) {
      outcome = 'error:$error';
    }
    _recorder.stop();
    await _recorder.export(config.runId, _metadata());
    if (mounted) setState(() => _status = 'done ($outcome)');
    print('BENCH_DONE:${config.runId}:$outcome');
  }

  Future<void> _waitForFirstIdle(Duration timeout) async {
    final deadline = DateTime.now().add(timeout);
    while (!_recorder.marks.containsKey('firstIdle') &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  static FrameStats? get _ffiStats =>
      FfiMapPlatform.live.lastOrNull?.renderer?.stats;

  static void _resetFfiStats() => _ffiStats?.reset();

  static Map<String, dynamic> _readFfiStats() {
    final stats = _ffiStats;
    if (stats == null) return const {};
    return {
      'rendered': stats.rendered,
      'skipped': stats.skipped,
      'intervalsUs': List<int>.of(stats.intervalsUs),
    };
  }

  Map<String, dynamic> _metadata() {
    final display = PlatformDispatcher.instance.displays.firstOrNull;
    return <String, dynamic>{
      'config': config.toJson(),
      'backend': benchBackend,
      'profileMode': kProfileMode,
      'displayRefreshRate': display?.refreshRate,
      'devicePixelRatio': display?.devicePixelRatio,
      'timestamp': DateTime.now().toIso8601String(),
    };
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Stack(
      children: [
        MapLibreMap(
          styleString: config.styleUrl,
          initialCameraPosition: const CameraPosition(
            target: LatLng(45.4642, 9.19),
            zoom: 11,
          ),
          annotationOrder: const [],
          onMapCreated: _onMapCreated,
          onStyleLoadedCallback: _onStyleLoaded,
          onMapIdle: _onMapIdle,
        ),
        Positioned(
          left: 8,
          top: 8,
          child: SafeArea(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0x99000000),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 4,
                ),
                child: Text(
                  '$benchBackend | ${config.scenario} | '
                  'i${config.iteration}${config.warmup ? ' warmup' : ''} | '
                  '$_status',
                  style: const TextStyle(
                    color: Color(0xFFFFFFFF),
                    fontSize: 11,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}
