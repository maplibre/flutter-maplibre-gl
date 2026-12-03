import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:maplibre_gl_native/src/native_runtimes.dart';
import 'package:maplibre_gl_native/src/platform/frame_target.dart';
import 'package:maplibre_gl_native/src/platform/native_platform.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart';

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

  void _onRendered() {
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

/// One map: its runtime, its render session on a SurfaceProducer texture,
/// and the frame loop.
final class MapRenderer {
  MapRenderer._(
    this.runtime,
    this.map,
    this._target,
    this._extent,
    this.pacing,
  );

  final RuntimeHandle runtime;
  final MapHandle map;
  final FrameTarget _target;
  final FramePacing pacing;
  LogicalExtent _extent;
  late RenderSessionHandle _session;

  final stats = FrameStats();

  /// Runtime events of this map, on the UI isolate.
  void Function(RuntimeEvent event)? onEvent;

  /// Each rendered frame, with the view it drew, once its result is drained.
  void Function(RenderFrameResult frame)? onFrame;

  int get textureId => _target.textureId;

  /// Called after a wake gave the map a new texture, as on iOS, so the
  /// `Texture` widget shows the new [textureId].
  VoidCallback? onTextureChanged;

  /// The attached render session, or null while the map sleeps or after
  /// dispose. Feature queries answer from its latest frame.
  RenderSessionHandle? get session => _disposed || _asleep ? null : _session;
  LogicalExtent get extent => _extent;

  var _disposed = false;

  /// Whether the map stops rendering (`pauseMap`): it keeps its last frame on
  /// screen and renders the latest state on resume.
  bool get paused => _paused;
  var _paused = false;
  set paused(bool paused) {
    if (paused == _paused) return;
    _paused = paused;
    if (!paused) _demandFrame();
  }

  /// The most frames per second (`setMaximumFps`), or null for the display's
  /// refresh rate. Only the Dart demand loop honors it.
  int? maximumFps;
  int? _pendingToken;
  var _nextToken = 1;

  /// When the last demand went out, on [_clock], and the timer that holds
  /// the next one back until a display refresh has passed.
  final _clock = Stopwatch()..start();
  Duration? _lastDemandAt;
  Timer? _capTimer;

  static Future<MapRenderer> create({
    required LogicalExtent extent,
    required FramePacing pacing,
    Future<void> Function(MapHandle map)? setUp,
  }) async {
    final target = NativePlatform.current.createTarget(extent);
    MapRenderer? renderer;
    final early = <RuntimeEvent>[];
    final runtime = await NativeRuntimes.create();
    await runtime.setEventHandler(
      RuntimeEventHandler(
        callback: (events) {
          final r = renderer;
          if (r == null) {
            early.addAll(events);
          } else {
            events.forEach(r._onEvent);
          }
        },
      ),
    );
    final map = runtime.createMap(MapOptions(initialExtent: extent));
    await Future.wait([map.ready, ?setUp?.call(map)]);
    renderer = MapRenderer._(runtime, map, target, extent, pacing);
    await renderer._attach();
    // Kept, with the events of the attach, until the caller is ready.
    renderer._pending!.insertAll(0, early);
    return renderer;
  }

  /// Events that arrived before [start]: a style that loads from the cache
  /// can be loaded before the caller set [onEvent].
  List<RuntimeEvent>? _pending = [];

  /// Delivers the events kept so far to [onEvent], and every later one as it
  /// arrives. Call it once [onEvent] is set.
  void start() {
    final pending = _pending;
    _pending = null;
    if (_disposed || pending == null) return;
    pending.forEach(_onEvent);
  }

  void _onEvent(RuntimeEvent event) {
    if (_disposed) return;
    if (_pending case final pending?) {
      pending.add(event);
      return;
    }
    onEvent?.call(event);
  }

  Future<void> _attach() async {
    _session = _target.attach(
      map,
      _extent,
      RenderSessionAttachOptions(
        driver: RenderDriverKind.coreWorker,
        frameWake: Wake(callback: _drainFrames),
      ),
    );
    await _session.ready;
    switch (pacing) {
      case FramePacing.library:
        // Must run on a thread with an ALooper: the UI thread is Android's
        // main thread while Flutter merges the UI and platform threads.
        _session.setFramePacing(options: const FramePacingOptions());
      case FramePacing.dartDemand:
        _demandFrame();
    }
  }

  /// The time between two refreshes of the display that shows the map.
  static Duration get _refreshInterval {
    final rate = SchedulerBinding.instance.platformDispatcher.displays
        .map((display) => display.refreshRate)
        .firstWhere((rate) => rate > 0, orElse: () => 60);
    return Duration(microseconds: (1e6 / rate).round());
  }

  /// Arms a demand for the map's next update, but not sooner than one
  /// display refresh after the last one: a demand renders as soon as the map
  /// changes, so during an animation an uncapped loop renders far more frames
  /// than the display shows, and Flutter drops all but the newest.
  void _demandFrame() {
    if (_disposed ||
        _asleep ||
        _paused ||
        _pendingToken != null ||
        _capTimer != null) {
      return;
    }
    final now = _clock.elapsed;
    // A little early, so timer jitter doesn't push every frame past a vsync.
    var minimum = _refreshInterval * 0.9;
    if (maximumFps case final fps? when fps > 0) {
      final capped = Duration(microseconds: (1e6 / fps * 0.9).round());
      if (capped > minimum) minimum = capped;
    }
    if (_lastDemandAt case final last? when now - last < minimum) {
      _capTimer = Timer(minimum - (now - last), () {
        _capTimer = null;
        _demandFrame();
      });
      return;
    }
    _lastDemandAt = now;
    final token = _nextToken++;
    _pendingToken = token;
    _session.demandFrame(
      FrameDemand(flags: FrameDemandFlag.waitForUpdate, token: token),
    );
  }

  void _drainFrames() {
    if (_disposed || _asleep) return;
    final session = _session;
    RenderFrameResult? rendered;
    var answered = false;
    var notReady = false;
    for (final result in session.drainFrameResults()) {
      if (result.disposition == RenderResult.rendered) {
        stats._onRendered();
        rendered = result;
      } else {
        stats.skipped++;
      }
      if (pacing == FramePacing.dartDemand && result.token == _pendingToken) {
        _pendingToken = null;
        answered = true;
        notReady = result.disposition == RenderResult.targetNotReady;
      }
    }
    if (rendered == null) {
      if (answered) notReady ? _retryLater() : _demandFrame();
      return;
    }
    final frame = rendered;
    // The target hands the frame to Flutter before the next one is demanded,
    // so a ring target never renders into the image on screen.
    unawaited(
      _enqueue(() async {
        if (_disposed || _asleep || !identical(session, _session)) return;
        if (await _target.present(session)) onFrame?.call(frame);
      }).whenComplete(() {
        if (answered) _demandFrame();
      }),
    );
  }

  void _retryLater() {
    _capTimer?.cancel();
    _capTimer = Timer(const Duration(milliseconds: 16), () {
      _capTimer = null;
      _demandFrame();
    });
  }

  /// Session changes run one after the other, in the order they were asked.
  Future<void> _queue = Future.value();

  Future<void> _enqueue(Future<void> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.catchError((Object error) {
      debugPrint('maplibre_gl_native: $error');
    });
    return result;
  }

  var _asleep = false;
  var _wantAsleep = false;

  /// Puts the map to sleep while the app is hidden, or wakes it. Asleep, the
  /// session is released, which frees the renderer's GPU memory; the map keeps
  /// its style, sources and camera, and a new session attaches on wake. The
  /// last call wins.
  void setAsleep({required bool asleep}) {
    _wantAsleep = asleep;
    unawaited(
      _enqueue(() async {
        if (_disposed || _wantAsleep == _asleep) return;
        if (_wantAsleep) {
          _asleep = true;
          _capTimer?.cancel();
          _capTimer = null;
          _pendingToken = null;
          if (pacing == FramePacing.library) _session.setFramePacing();
          await _target.beforeRelease(_session);
          await _session.release();
          _target.releaseTexture();
        } else {
          _asleep = false;
          _target.restoreTexture();
          onTextureChanged?.call();
          await _attach();
        }
      }),
    );
  }

  /// Sizes the texture and the session. A new Surface moves the session.
  Future<void> resize(LogicalExtent extent) => _enqueue(() => _resize(extent));

  Future<void> _resize(LogicalExtent extent) async {
    if (_disposed || extent == _extent) return;
    _extent = extent;
    // A sleeping map attaches at the new extent when it wakes.
    if (_asleep) return;
    await _target.resize(_session, extent);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _capTimer?.cancel();
    await _queue;
    try {
      if (!_asleep) {
        if (pacing == FramePacing.library) _session.setFramePacing();
        await _target.beforeRelease(_session);
        // Unlike abandon(), release() detaches off the UI thread.
        await _session.release();
      }
      await map.release();
      await NativeRuntimes.release(runtime);
    } on Object catch (error) {
      debugPrint('maplibre_gl_native: dispose failed: $error');
    } finally {
      _target.dispose();
    }
  }
}
