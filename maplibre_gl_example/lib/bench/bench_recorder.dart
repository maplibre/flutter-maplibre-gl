// The export goes to logcat through print: debugPrint throttles its output.
// ignore_for_file: avoid_print

/// Measurement collection for one benchmark run.
///
/// Collects:
/// - Flutter frame timings ([SchedulerBinding.addTimingsCallback]). Both
///   backends show the map through a Flutter texture, so a new map frame on
///   screen is a Flutter raster frame on both;
/// - named phases, each with the process CPU time spent inside it and, on the
///   FFI backend, the map renderer's own frame counters;
/// - API latencies, counters and timestamps (marks).
///
/// Results leave the device as gzip+base64 chunks on logcat (see [export]),
/// so a profile build needs no storage permission or run-as access.
library;

import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:ui' show FramePhase;

import 'package:flutter/scheduler.dart';

class BenchPhase {
  BenchPhase(this.name, this.startUs, this.cpuStart);

  final String name;
  final int startUs;
  final int? cpuStart;
  int? endUs;
  int? cpuEnd;
  Map<String, dynamic>? mapStats;

  Map<String, dynamic> toJson() => {
    'name': name,
    'startUs': startUs,
    'endUs': endUs,
    'cpuJiffies': cpuStart == null || cpuEnd == null
        ? null
        : cpuEnd! - cpuStart!,
    'mapStats': mapStats,
  };
}

class BenchRecorder {
  // Flutter frame timings, on the Timeline.now clock.
  final List<int> _vsyncStartUs = <int>[];
  final List<int> _rasterFinishUs = <int>[];
  final List<int> _buildUs = <int>[];
  final List<int> _rasterUs = <int>[];

  final List<BenchPhase> phases = <BenchPhase>[];
  final Map<String, int> marks = <String, int>{};
  final Map<String, List<int>> latencySeries = <String, List<int>>{};
  final Map<String, num> counters = <String, num>{};

  TimingsCallback? _timingsCallback;
  int? _startUs;

  /// Timestamp on the same clock as the recorded frame timings.
  int get nowUs => Timeline.now;

  void start() {
    if (_timingsCallback != null) return;
    _startUs = nowUs;
    _timingsCallback = (timings) {
      for (final t in timings) {
        _vsyncStartUs.add(t.timestampInMicroseconds(FramePhase.vsyncStart));
        _rasterFinishUs.add(
          t.timestampInMicroseconds(FramePhase.rasterFinish),
        );
        _buildUs.add(t.buildDuration.inMicroseconds);
        _rasterUs.add(t.rasterDuration.inMicroseconds);
      }
    };
    SchedulerBinding.instance.addTimingsCallback(_timingsCallback!);
  }

  void stop() {
    final callback = _timingsCallback;
    if (callback != null) {
      SchedulerBinding.instance.removeTimingsCallback(callback);
      _timingsCallback = null;
    }
  }

  void mark(String name) => marks[name] = nowUs;

  void count(String name, num value) => counters[name] = value;

  void recordLatency(String series, int micros) =>
      latencySeries.putIfAbsent(series, () => <int>[]).add(micros);

  BenchPhase startPhase(String name) {
    final phase = BenchPhase(name, nowUs, readOwnCpuJiffies());
    phases.add(phase);
    return phase;
  }

  void endPhase(BenchPhase phase, {Map<String, dynamic>? mapStats}) {
    phase
      ..endUs = nowUs
      ..cpuEnd = readOwnCpuJiffies()
      ..mapStats = mapStats;
  }

  /// utime+stime of this process (all threads) in clock ticks, from
  /// /proc/self/stat.
  static int? readOwnCpuJiffies() {
    try {
      final stat = File('/proc/self/stat').readAsStringSync();
      // Fields after the parenthesized comm; utime and stime are fields 14
      // and 15 of the full line (1-based).
      final tail = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
      return int.parse(tail[11]) + int.parse(tail[12]);
    } on Exception {
      return null;
    }
  }

  /// Milliseconds since this process started, from /proc (10 ms resolution).
  static double? processAgeMs() {
    try {
      final stat = File('/proc/self/stat').readAsStringSync();
      final tail = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
      // starttime is field 22 of the full line, in clock ticks since boot.
      final startTicks = int.parse(tail[19]);
      final uptimeS = double.parse(
        File('/proc/uptime').readAsStringSync().split(' ').first,
      );
      return uptimeS * 1000 - startTicks * 10;
    } on Exception {
      return null;
    }
  }

  Map<String, dynamic> toJson(Map<String, dynamic> metadata) => {
    'metadata': metadata,
    'startUs': _startUs,
    'endUs': nowUs,
    'maxRssBytes': ProcessInfo.maxRss,
    'marks': marks,
    'counters': counters,
    'latencyUs': latencySeries,
    'phases': [for (final phase in phases) phase.toJson()],
    'flutterFrames': {
      'vsyncStartUs': _vsyncStartUs,
      'rasterFinishUs': _rasterFinishUs,
      'buildUs': _buildUs,
      'rasterUs': _rasterUs,
    },
  };

  /// Prints the result JSON to logcat as gzip+base64 chunks framed by
  /// BEGIN/END markers that the orchestrator reassembles.
  Future<void> export(String runId, Map<String, dynamic> metadata) async {
    final bytes = gzip.encode(utf8.encode(jsonEncode(toJson(metadata))));
    final encoded = base64Encode(bytes);
    // Android splits log lines around 1 KB; stay well below. The BEGIN
    // marker carries the payload length so the host can check reassembly.
    const chunkSize = 700;
    final chunkCount = (encoded.length + chunkSize - 1) ~/ chunkSize;
    print('BENCHV1:BEGIN:$runId:$chunkCount:${encoded.length}');
    for (var i = 0; i < chunkCount; i++) {
      final end = (i + 1) * chunkSize;
      print(
        'BENCHV1:CHUNK:$runId:$i:'
        '${encoded.substring(i * chunkSize, end > encoded.length ? encoded.length : end)}',
      );
      // Pace the dump: an unthrottled burst can make logd drop lines.
      await Future<void>.delayed(const Duration(milliseconds: 3));
    }
    print('BENCHV1:END:$runId');
  }
}
