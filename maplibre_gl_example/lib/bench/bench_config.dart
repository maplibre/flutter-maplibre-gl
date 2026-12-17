/// Benchmark run configuration, decoded from the initial route string.
///
/// The orchestrator (tool/bench/run_bench.dart) launches each run with
/// `adb shell am start ... --es route '/bench?scenario=...&run=...'`, and
/// `FlutterActivity` exposes that extra as the default route. Manual runs
/// without a route use the defaults below.
///
/// The backend is not part of the route: it is fixed at build time with
/// `--dart-define=FFI=true|false`, so the two APKs run the same Dart code.
library;

/// True when this build runs on the FFI engine (maplibre_gl_native).
const bool benchUsesFfi = bool.fromEnvironment('FFI');

/// Backend id written in every result: `ffi` or `sdk`.
const String benchBackend = benchUsesFfi ? 'ffi' : 'sdk';

class BenchConfig {
  const BenchConfig({
    required this.scenario,
    required this.runId,
    required this.styleUrl,
    required this.offline,
    required this.warmup,
    required this.iteration,
    required this.stepSeconds,
    required this.pacing,
  });

  factory BenchConfig.fromRoute(String route) {
    // The default route is "/" when no extra is passed.
    final params = (Uri.tryParse(route) ?? Uri(path: '/')).queryParameters;
    return BenchConfig(
      scenario: params['scenario'] ?? 'camera',
      runId: params['run'] ?? 'manual',
      styleUrl:
          params['style'] ?? 'https://tiles.openfreemap.org/styles/liberty',
      offline: params['offline'] == '1',
      warmup: params['warmup'] == '1',
      iteration: int.tryParse(params['iteration'] ?? '') ?? 0,
      stepSeconds: int.tryParse(params['step_s'] ?? '') ?? 10,
      pacing: params['pacing'],
    );
  }

  /// Scenario key, see `benchScenarios`.
  final String scenario;

  /// Correlation id assigned by the orchestrator; tags every logcat line.
  final String runId;

  final String styleUrl;

  /// Cut the network before the style loads, so the run is served from the
  /// tile cache filled by the warm-up pass.
  final bool offline;

  /// Warm-up run: executed like any other, discarded by the aggregator.
  final bool warmup;

  final int iteration;

  /// Duration of one timed step (live updates, camera orbit) in seconds.
  final int stepSeconds;

  /// FFI frame pacing (`library` or `dartDemand`), or null for the default.
  /// Ignored by the SDK backend.
  final String? pacing;

  Map<String, dynamic> toJson() => {
    'backend': benchBackend,
    'scenario': scenario,
    'runId': runId,
    'styleUrl': styleUrl,
    'offline': offline,
    'warmup': warmup,
    'iteration': iteration,
    'stepSeconds': stepSeconds,
    'pacing': pacing,
  };
}
