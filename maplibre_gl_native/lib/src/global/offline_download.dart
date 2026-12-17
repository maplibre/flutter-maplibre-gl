import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:maplibre_gl_native/src/global/offline_codec.dart';
import 'package:maplibre_gl_platform_interface/download_region_status.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// The tile count limit until the app sets one: none.
///
/// The MapLibre Android SDK defaults to 6,000 tiles, but it counts only the
/// tiles of `maplibre://` sources, across the whole database. Tiles of any
/// other URL never reach that limit, so Android downloads regions of any size
/// until the app sets a limit. Enforcing 6,000 here would fail downloads that
/// complete on Android.
const int? defaultTileCountLimit = null;

/// Whether [status] shows a region that needs or holds more tiles than
/// [limit]. No [limit] is never exceeded.
bool exceedsTileCountLimit(mln.OfflineRegionStatus status, int? limit) =>
    limit != null &&
    math.max(status.requiredTileCount, status.completedTileCount) > limit;

/// What a status of a download asks the platform to do.
sealed class StatusStep {
  const StatusStep();
}

/// Nothing to do: the status is dropped.
final class IgnoreStatus extends StatusStep {
  const IgnoreStatus();
}

/// Report [event] to the listener.
final class ReportProgress extends StatusStep {
  const ReportProgress(this.event);
  final InProgress event;
}

/// The region holds every resource: the download is over.
final class FinishDownload extends StatusStep {
  const FinishDownload();
}

/// The region needs more tiles than [limit]: the download is over.
final class ExceedTileLimit extends StatusStep {
  const ExceedTileLimit(this.limit);
  final int limit;
}

/// One download that the platform follows, and what Android's observer
/// remembers about it.
///
/// A download started by `downloadOfflineRegion` is [followed]: it reports
/// events, even with no listener, and loses its region over the tile count
/// limit. One that `resumeOfflineRegionDownload` started for a region no call
/// of this session follows is not: it reports nothing and keeps its region,
/// as on Android.
final class TrackedDownload {
  TrackedDownload(this.regionId, {required this.followed, this.onEvent});

  final int regionId;
  final bool followed;
  final void Function(DownloadRegionStatus event)? onEvent;

  /// The minimum time between two progress events. When the tiles come from
  /// the cache the library reports hundreds of statuses a second, which would
  /// flood the isolate. Final events always go out.
  static const progressInterval = Duration(milliseconds: 100);

  /// The last status the download reported.
  mln.OfflineRegionStatus? get lastStatus => _lastStatus;
  mln.OfflineRegionStatus? _lastStatus;

  /// Whether the download is over: later statuses are dropped.
  bool get ended => _ended;
  bool _ended = false;

  /// Whether the app paused the download. The library reports the pause only
  /// after the call that asked for it returns, so until then its last status
  /// still reads active.
  bool paused = false;

  Duration? _lastProgressAt;
  int _lastCompletedCount = -1;
  bool _startReported = false;
  bool _closed = false;

  /// What to do with [status], reported at [now] while the tile count limit
  /// is [tileCountLimit].
  StatusStep onStatus(
    mln.OfflineRegionStatus status, {
    required Duration now,
    required int? tileCountLimit,
  }) {
    if (_ended) return const IgnoreStatus();
    _lastStatus = status;
    final limitStep = checkLimit(tileCountLimit);
    if (limitStep is ExceedTileLimit) return limitStep;
    if (isStatusComplete(status)) {
      _ended = true;
      return const FinishDownload();
    }
    if (!followed) return const IgnoreStatus();
    final lastProgressAt = _lastProgressAt;
    if (lastProgressAt != null && now - lastProgressAt < progressInterval) {
      return const IgnoreStatus();
    }
    // After a pause and resume the library may report a stale lower count
    // before it catches up, which would move the progress back.
    final completed = status.completedResourceCount;
    if (_lastCompletedCount >= 0 && completed < _lastCompletedCount) {
      return const IgnoreStatus();
    }
    _lastProgressAt = now;
    _lastCompletedCount = completed;
    return ReportProgress(
      InProgress(
        downloadProgress(status),
        completedResourceCount: completed,
        requiredResourceCount: status.requiredResourceCount,
        completedResourceSize: status.completedResourceSize,
      ),
    );
  }

  /// Whether the last status exceeds [limit], for a limit that changes while
  /// the download runs. Only an active download is checked: as on Android, a
  /// paused one meets the limit when it resumes.
  StatusStep checkLimit(int? limit) {
    final status = _lastStatus;
    if (_ended ||
        paused ||
        status == null ||
        status.downloadState != mln.OfflineRegionDownloadState.active ||
        !exceedsTileCountLimit(status, limit)) {
      return const IgnoreStatus();
    }
    _ended = true;
    return ExceedTileLimit(limit!);
  }

  /// Ends the download: later statuses are dropped.
  void end() => _ended = true;

  /// Reports the start of the download, once, as Android does right after it
  /// creates the region.
  void reportStart() {
    if (_startReported || _closed) return;
    _startReported = true;
    _deliver(InProgress(0.0));
  }

  /// Reports [event], after the start. A [Success] or [Error] is the last
  /// event.
  void report(DownloadRegionStatus event) {
    if (_closed) return;
    reportStart();
    if (event is Success || event is Error) _closed = true;
    _deliver(event);
  }

  void _deliver(DownloadRegionStatus event) =>
      deliverDownloadEvent(onEvent, event);
}

/// Calls [listener] with [event]. What the listener throws goes to
/// [FlutterError.reportError], so the download goes on.
void deliverDownloadEvent(
  void Function(DownloadRegionStatus event)? listener,
  DownloadRegionStatus event,
) {
  if (listener == null) return;
  try {
    listener(event);
  } catch (exception, stack) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: exception,
        stack: stack,
        library: 'maplibre_gl_native',
        context: ErrorDescription('while reporting an offline download'),
      ),
    );
  }
}
