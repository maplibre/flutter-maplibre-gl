// The engine's frame pacing types, without dart:ffi, so that code shared
// with the web compiles there.

import 'package:flutter/foundation.dart' show internal;

/// Who decides when the map renders a frame.
enum FramePacing {
  /// The library, at each display refresh after the map changed
  /// (`RenderSessionHandle.setFramePacing`, through `AChoreographer` on
  /// Android). Dart only drains the results.
  library,

  /// Dart: it demands the next frame each time one finished, at most once
  /// per display refresh, and the demand waits for a newer map update. Every
  /// frame takes a turn on the UI isolate.
  dartDemand,
}

/// Frame counters of one map, for the pacing comparison.
final class FrameStats {
  int rendered = 0;
  int skipped = 0;
  final _watch = Stopwatch()..start();
  Duration? _last;
  final List<int> intervalsUs = [];

  /// Counts a frame that reached the screen.
  @internal
  void markRendered() {
    rendered++;
    final now = _watch.elapsed;
    if (_last case final last?) intervalsUs.add((now - last).inMicroseconds);
    _last = now;
  }

  void reset() {
    rendered = 0;
    skipped = 0;
    intervalsUs.clear();
    _last = null;
    _watch.reset();
  }

  /// Frames per second over the time since [reset].
  double get fps => rendered / (_watch.elapsedMicroseconds / 1e6);

  /// Share of intervals above [budgetMs], a dropped frame at 60 Hz.
  double jankShare({double budgetMs = 1000 / 60 * 1.5}) {
    if (intervalsUs.isEmpty) return 0;
    final slow = intervalsUs.where((us) => us / 1000 > budgetMs).length;
    return slow / intervalsUs.length;
  }

  @override
  String toString() {
    final sorted = [...intervalsUs]..sort();
    String p(double q) => sorted.isEmpty
        ? '-'
        : (sorted[((sorted.length - 1) * q).round()] / 1000).toStringAsFixed(1);
    return 'frames=$rendered fps=${fps.toStringAsFixed(1)} '
        'jank=${(jankShare() * 100).toStringAsFixed(1)}% '
        'interval p50=${p(.5)}ms p95=${p(.95)}ms p99=${p(.99)}ms';
  }
}
