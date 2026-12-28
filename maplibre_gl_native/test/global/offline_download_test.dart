import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/global/offline_download.dart';
import 'package:maplibre_gl_platform_interface/download_region_status.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

mln.OfflineRegionStatus status({
  int completed = 0,
  int required = 10,
  int completedTiles = 0,
  int requiredTiles = 0,
  bool active = true,
}) => mln.OfflineRegionStatus(
  downloadState: active
      ? mln.OfflineRegionDownloadState.active
      : mln.OfflineRegionDownloadState.inactive,
  completedResourceCount: completed,
  requiredResourceCount: required,
  completedResourceSize: completed * 100,
  completedTileCount: completedTiles,
  requiredTileCount: requiredTiles,
);

Duration ms(int value) => Duration(milliseconds: value);

void main() {
  test('there is no tile count limit until the app sets one', () {
    expect(defaultTileCountLimit, isNull);
    expect(exceedsTileCountLimit(status(requiredTiles: 100000), null), isFalse);
    expect(exceedsTileCountLimit(status(requiredTiles: 6000), 6000), isFalse);
    expect(exceedsTileCountLimit(status(requiredTiles: 6001), 6000), isTrue);
    expect(exceedsTileCountLimit(status(completedTiles: 6001), 6000), isTrue);
  });

  group('a followed download', () {
    late TrackedDownload download;
    setUp(() => download = TrackedDownload(1, followed: true));

    StatusStep step(mln.OfflineRegionStatus value, int at, [int? limit]) =>
        download.onStatus(value, now: ms(at), tileCountLimit: limit);

    test('reports progress at most every 100 ms', () {
      final first = step(status(completed: 2), 0);
      expect(first, isA<ReportProgress>());
      final event = (first as ReportProgress).event;
      expect(event.progress, 20.0);
      expect(event.completedResourceCount, 2);
      expect(event.requiredResourceCount, 10);
      expect(event.completedResourceSize, 200);
      expect(step(status(completed: 3), 50), isA<IgnoreStatus>());
      expect(step(status(completed: 4), 100), isA<ReportProgress>());
    });

    test('drops a count lower than the last reported', () {
      step(status(completed: 5), 0);
      expect(step(status(completed: 1), 200), isA<IgnoreStatus>());
      expect(step(status(completed: 6), 400), isA<ReportProgress>());
    });

    test('finishes once, even within the interval', () {
      step(status(completed: 5), 0);
      expect(step(status(completed: 10), 10), isA<FinishDownload>());
      expect(download.ended, isTrue);
      expect(step(status(completed: 10), 500), isA<IgnoreStatus>());
    });

    test('stops over the tile count limit before it completes', () {
      expect(
        step(status(completed: 10, requiredTiles: 11), 0, 10),
        isA<ExceedTileLimit>().having((s) => s.limit, 'limit', 10),
      );
      expect(download.ended, isTrue);
    });

    test('meets the limit only while active', () {
      expect(
        step(status(requiredTiles: 50, active: false), 0, 10),
        isA<ReportProgress>(),
      );
      expect(download.checkLimit(10), isA<IgnoreStatus>());
      step(status(requiredTiles: 50), 200);
      expect(download.checkLimit(100), isA<IgnoreStatus>());
      expect(download.checkLimit(49), isA<ExceedTileLimit>());
      expect(download.checkLimit(1), isA<IgnoreStatus>());
    });
  });

  test('a download nobody follows reports no progress', () {
    final download = TrackedDownload(1, followed: false);
    expect(
      download.onStatus(status(completed: 2), now: ms(0), tileCountLimit: null),
      isA<IgnoreStatus>(),
    );
    expect(
      download.onStatus(
        status(completed: 10),
        now: ms(0),
        tileCountLimit: null,
      ),
      isA<FinishDownload>(),
    );
  });

  group('events', () {
    late List<DownloadRegionStatus> events;
    late TrackedDownload download;
    setUp(() {
      events = [];
      download = TrackedDownload(1, followed: true, onEvent: events.add);
    });

    test('start once, before anything else', () {
      download.report(InProgress(50));
      download.reportStart();
      expect(events, [
        isA<InProgress>().having((e) => e.progress, 'progress', 0.0),
        isA<InProgress>().having((e) => e.progress, 'progress', 50.0),
      ]);
    });

    test('nothing after the last event', () {
      download
        ..reportStart()
        ..report(Success())
        ..report(InProgress(1))
        ..report(Success());
      expect(events, [isA<InProgress>(), isA<Success>()]);
    });

    test('a throwing listener does not stop the download', () {
      final errors = <FlutterErrorDetails>[];
      final previous = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = previous);
      TrackedDownload(1, followed: true, onEvent: (_) => throw StateError('x'))
        ..reportStart()
        ..report(Success());
      expect(errors, hasLength(2));
    });
  });
}
