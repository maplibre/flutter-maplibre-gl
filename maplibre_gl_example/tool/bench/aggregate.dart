// Benchmark aggregator: turns the per-run JSON files of run_bench.dart into
// report.md and summary.json in the same directory.
//
//   dart run tool/bench/aggregate.dart <results-dir>
//
// Warm-up and failed runs are skipped. Every metric is computed per run, then
// reported per backend as the median and the range across runs, with the
// FFI/SDK ratio of the medians.

// A command-line tool: its output is the terminal.
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

/// A frame over this many milliseconds from vsync to raster end missed the
/// 60 Hz budget.
const double slowFrameMs = 1000 / 60;

/// A gap over this many milliseconds between two frames shown means at least
/// one refresh at 60 Hz showed nothing new.
const double longGapMs = 25;

/// Metrics shown in the report, per scenario, with their direction.
const Map<String, List<(String, String, bool)>> reportMetrics = {
  'style_load': [
    ('mapCreated_ms', 'main() to map created, ms', false),
    ('styleLoaded_ms', 'main() to style loaded, ms', false),
    ('layersReady_ms', 'main() to first layers listed, ms', false),
    (
      'styleLoaded_since_process_ms',
      'process start to style loaded, ms',
      false,
    ),
    ('firstIdle_ms', 'main() to first idle, ms', false),
  ],
  'geojson_20k': [
    ('set_call_p50_ms', 'setGeoJsonSource call, p50 ms', false),
    ('set_to_idle_p50_ms', 'call to map idle, p50 ms', false),
    ('max_rss_mb', 'peak RSS, MB', false),
  ],
  'live_2000': [
    ('updates_per_s', 'updates per second', true),
    ('update_p50_ms', 'update call, p50 ms', false),
    ('update_p95_ms', 'update call, p95 ms', false),
    ('live_2000.fps', 'frames shown per second', true),
    ('live_2000.slow_pct', 'slow frames (> 16.7 ms), %', false),
    ('live_2000.cpu_pct', 'process CPU, % of one core', false),
    ('max_rss_mb', 'peak RSS, MB', false),
  ],
  'query': [
    ('point_p50_ms', 'point query, p50 ms', false),
    ('point_p95_ms', 'point query, p95 ms', false),
    ('rect_p50_ms', 'viewport query, p50 ms', false),
    ('rect_p95_ms', 'viewport query, p95 ms', false),
  ],
  'camera': [
    ('fly.fps', 'fly: frames shown per second', true),
    ('fly.gap_pct', 'fly: gaps over 25 ms, %', false),
    ('fly.gap_p95_ms', 'fly: frame interval p95, ms', false),
    ('fly.cpu_pct', 'fly: process CPU, % of one core', false),
    ('orbit.fps', 'orbit: frames shown per second', true),
    ('orbit.gap_pct', 'orbit: gaps over 25 ms, %', false),
    ('orbit.gap_p95_ms', 'orbit: frame interval p95, ms', false),
    ('orbit.cpu_pct', 'orbit: process CPU, % of one core', false),
  ],
  'camera_ui_load': [
    ('orbit_ui_load.fps', 'frames shown per second', true),
    ('orbit_ui_load.gap_pct', 'gaps over 25 ms, %', false),
    ('orbit_ui_load.gap_p95_ms', 'frame interval p95, ms', false),
  ],
};

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('usage: dart run tool/bench/aggregate.dart <results-dir>');
    exit(2);
  }
  final dir = Directory(args.first);
  // scenario -> metric -> backend -> one value per run.
  final table = <String, Map<String, Map<String, List<num>>>>{};
  var runCount = 0;
  for (final file in dir.listSync().whereType<File>()) {
    final name = file.uri.pathSegments.last;
    if (!name.endsWith('.json') ||
        const {'index.json', 'summary.json', 'host.json'}.contains(name)) {
      continue;
    }
    final run = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    final host = (run['host'] as Map).cast<String, dynamic>();
    if (host['outcome'] != 'ok' || host['warmup'] == true) continue;
    runCount++;
    final scenario = host['scenario'] as String;
    final backend = host['backend'] as String;
    for (final entry in analyzeRun(run).entries) {
      table
          .putIfAbsent(scenario, () => {})
          .putIfAbsent(entry.key, () => {})
          .putIfAbsent(backend, () => [])
          .add(entry.value);
    }
  }
  if (runCount == 0) {
    stderr.writeln('no measured runs in ${dir.path}');
    exit(1);
  }
  final summary = {
    for (final scenario in table.entries)
      scenario.key: {
        for (final metric in scenario.value.entries)
          metric.key: {
            for (final backend in metric.value.entries)
              backend.key: {
                'runs': backend.value,
                'median': median(backend.value),
                'min': backend.value.reduce(math.min),
                'max': backend.value.reduce(math.max),
              },
          },
      },
  };
  File(
    '${dir.path}/summary.json',
  ).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(summary));
  final report = renderReport(table, runCount);
  File('${dir.path}/report.md').writeAsStringSync(report);
  print(report);
}

/// Every metric of one run, keyed `metric` or `phase.metric`.
Map<String, num> analyzeRun(Map<String, dynamic> run) {
  final out = <String, num>{};
  final frames = (run['flutterFrames'] as Map).cast<String, dynamic>();
  final vsync = (frames['vsyncStartUs'] as List).cast<num>();
  final rasterEnd = (frames['rasterFinishUs'] as List).cast<num>();

  for (final raw in run['phases'] as List) {
    final phase = (raw as Map).cast<String, dynamic>();
    final name = phase['name'] as String;
    final start = phase['startUs'] as num;
    final end = (phase['endUs'] as num?) ?? start;
    final seconds = (end - start) / 1e6;
    if (seconds <= 0) continue;
    out['$name.phase_s'] = seconds;

    // Flutter frames shown inside the phase. With both backends the map is a
    // Flutter texture, so each new map image on screen is one raster frame.
    final shown = <num>[];
    final spansMs = <num>[];
    for (var i = 0; i < rasterEnd.length; i++) {
      if (rasterEnd[i] >= start && rasterEnd[i] < end) {
        shown.add(rasterEnd[i]);
        spansMs.add((rasterEnd[i] - vsync[i]) / 1000);
      }
    }
    shown.sort();
    out['$name.fps'] = shown.length / seconds;
    if (spansMs.isNotEmpty) {
      out['$name.slow_pct'] =
          spansMs.where((s) => s > slowFrameMs).length / spansMs.length * 100;
    }
    final gapsMs = [
      for (var i = 1; i < shown.length; i++) (shown[i] - shown[i - 1]) / 1000,
    ];
    if (gapsMs.isNotEmpty) {
      out['$name.gap_p50_ms'] = percentile(gapsMs, 50);
      out['$name.gap_p95_ms'] = percentile(gapsMs, 95);
      out['$name.gap_pct'] =
          gapsMs.where((g) => g > longGapMs).length / gapsMs.length * 100;
    }
    final cpu = phase['cpuJiffies'] as num?;
    // Clock ticks are 10 ms on Android; as % of one core.
    if (cpu != null) out['$name.cpu_pct'] = cpu * 10 / 1000 / seconds * 100;

    final map = (phase['mapStats'] as Map?)?.cast<String, dynamic>();
    if (map != null && map['rendered'] != null) {
      out['$name.map_fps'] = (map['rendered'] as num) / seconds;
      final intervals = (map['intervalsUs'] as List).cast<num>();
      if (intervals.isNotEmpty) {
        out['$name.map_gap_pct'] =
            intervals.where((us) => us / 1000 > longGapMs).length /
            intervals.length *
            100;
      }
    }
  }

  final marks = (run['marks'] as Map).cast<String, dynamic>();
  final origin = marks['main'] as num?;
  if (origin != null) {
    for (final mark in const [
      'mapCreated',
      'styleLoaded',
      'layersReady',
      'firstIdle',
    ]) {
      final value = marks[mark] as num?;
      if (value != null) out['${mark}_ms'] = (value - origin) / 1000;
    }
  }
  for (final entry in (run['latencyUs'] as Map).entries) {
    final samples = (entry.value as List).cast<num>();
    if (samples.isEmpty) continue;
    out['${entry.key}_p50_ms'] = percentile(samples, 50) / 1000;
    out['${entry.key}_p95_ms'] = percentile(samples, 95) / 1000;
  }
  for (final entry in (run['counters'] as Map).entries) {
    out[entry.key as String] = entry.value as num;
  }
  out['max_rss_mb'] = (run['maxRssBytes'] as num) / (1024 * 1024);
  return out;
}

num percentile(List<num> values, int p) {
  final sorted = [...values]..sort();
  return sorted[(p / 100 * (sorted.length - 1)).round()];
}

num median(List<num> values) {
  final sorted = [...values]..sort();
  final mid = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[mid]
      : (sorted[mid - 1] + sorted[mid]) / 2;
}

String fmt(num value) => value.abs() >= 100
    ? value.toStringAsFixed(0)
    : value.abs() >= 10
    ? value.toStringAsFixed(1)
    : value.toStringAsFixed(2);

String renderReport(
  Map<String, Map<String, Map<String, List<num>>>> table,
  int runCount,
) {
  final out = StringBuffer()
    ..writeln('# SDK vs FFI benchmark')
    ..writeln()
    ..writeln(
      'Measured runs: $runCount. Values: median (min to max) across runs. '
      'Ratio: FFI median / SDK median; the last column says which side is '
      'better.',
    )
    ..writeln();
  for (final scenario in reportMetrics.keys) {
    final metrics = table[scenario];
    if (metrics == null) continue;
    out
      ..writeln('## $scenario')
      ..writeln()
      ..writeln('| Metric | SDK | FFI | FFI/SDK | Better |')
      ..writeln('| --- | --- | --- | --- | --- |');
    for (final (key, label, higherIsBetter) in reportMetrics[scenario]!) {
      final byBackend = metrics[key];
      if (byBackend == null) continue;
      String cell(String backend) {
        final values = byBackend[backend];
        if (values == null || values.isEmpty) return '-';
        final lo = values.reduce(math.min);
        final hi = values.reduce(math.max);
        return '${fmt(median(values))} (${fmt(lo)} to ${fmt(hi)}), '
            'n=${values.length}';
      }

      final sdk = byBackend['sdk'];
      final ffi = byBackend['ffi'];
      var ratio = '-';
      var better = '-';
      if (sdk != null && ffi != null && median(sdk) != 0) {
        final r = median(ffi) / median(sdk);
        ratio = r.toStringAsFixed(2);
        if ((r - 1).abs() < 0.05) {
          better = 'tie';
        } else {
          better = (r > 1) == higherIsBetter ? 'FFI' : 'SDK';
        }
      }
      out.writeln(
        '| $label | ${cell('sdk')} | ${cell('ffi')} | $ratio | $better |',
      );
    }
    out.writeln();
  }
  // Everything else, for digging.
  out
    ..writeln('## All metrics (medians)')
    ..writeln()
    ..writeln('| Scenario | Metric | SDK | FFI |')
    ..writeln('| --- | --- | --- | --- |');
  for (final scenario in table.entries) {
    final keys = scenario.value.keys.toList()..sort();
    for (final key in keys) {
      final byBackend = scenario.value[key]!;
      String cell(String b) =>
          byBackend[b] == null ? '-' : fmt(median(byBackend[b]!));
      out.writeln(
        '| ${scenario.key} | $key | ${cell('sdk')} | ${cell('ffi')} |',
      );
    }
  }
  return out.toString();
}
