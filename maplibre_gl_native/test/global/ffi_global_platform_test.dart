import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/global/ffi_global_platform.dart';
import 'package:maplibre_gl_native/src/global/offline_codec.dart';
import 'package:maplibre_gl_platform_interface/download_region_status.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

import 'fakes.dart';

Matcher platformError(String code, [Object? message = anything]) =>
    isA<PlatformException>()
        .having((e) => e.code, 'code', code)
        .having((e) => e.message, 'message', message);

Matcher errorEvent(String code) => isA<Error>().having(
  (e) => e.cause.code,
  'cause.code',
  code,
);

final area = OfflineRegionDefinition(
  bounds: LatLngBounds(
    southwest: const LatLng(1, 2),
    northeast: const LatLng(3, 4),
  ),
  mapStyleUrl: 'https://example.com/style.json',
  minZoom: 0,
  maxZoom: 10,
);

mln.OfflineRegionStatus status({
  int completed = 0,
  int required = 10,
  int requiredTiles = 0,
  bool active = true,
}) => mln.OfflineRegionStatus(
  downloadState: active
      ? mln.OfflineRegionDownloadState.active
      : mln.OfflineRegionDownloadState.inactive,
  completedResourceCount: completed,
  requiredResourceCount: required,
  requiredTileCount: requiredTiles,
);

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  late FakeGlobalNative native;
  late FfiGlobalPlatform platform;
  FakeStore store() => native.store;

  setUp(() {
    native = FakeGlobalNative();
    platform = FfiGlobalPlatform(native: native);
  });

  group('downloadOfflineRegion', () {
    test('creates, starts and reports the download to its end', () async {
      final events = <DownloadRegionStatus>[];
      final region = await platform.downloadOfflineRegion(
        area,
        metadata: {'name': 'home'},
        onEvent: events.add,
      );
      expect(region.id, 1);
      expect(region.metadata, {'name': 'home'});
      expect(region.definition.toMap(), area.toMap());
      final stored = store().regions[1]!;
      expect(stored.active, isTrue);
      expect(stored.observed, isTrue);
      expect(
        stored.definition.pixelRatio,
        2,
      );
      expect(events, isEmpty, reason: 'the start follows the answer');

      // The start, then the status the library reports for it.
      await settle();
      native.now = const Duration(seconds: 1);
      store().emit(1, status(completed: 4));
      native.now = const Duration(seconds: 2);
      store().emit(1, status(completed: 10));
      await settle();
      expect(events, [
        isA<InProgress>().having((e) => e.progress, 'progress', 0.0),
        isA<InProgress>().having((e) => e.progress, 'progress', 0.0),
        isA<InProgress>().having((e) => e.progress, 'progress', 40.0),
        isA<Success>(),
      ]);
      expect(stored.active, isFalse);
      expect(stored.observed, isFalse);
    });

    test('reports the start before an early status', () async {
      final events = <DownloadRegionStatus>[];
      await platform.downloadOfflineRegion(area, onEvent: events.add);
      store().emit(1, status(completed: 10));
      expect(events, [isA<InProgress>(), isA<Success>()]);
      await settle();
      expect(events, hasLength(2));
    });

    test('checks the definition and metadata first', () async {
      await expectLater(
        platform.downloadOfflineRegion(
          OfflineRegionDefinition(
            bounds: area.bounds,
            mapStyleUrl: 'assets/style.json',
            minZoom: 0,
            maxZoom: 1,
          ),
        ),
        throwsA(platformError('INVALID_REGION_DEFINITION')),
      );
      await expectLater(
        platform.downloadOfflineRegion(area, metadata: {'n': double.nan}),
        throwsA(platformError('INVALID_ARGUMENT')),
      );
      expect(store().calls, isEmpty);
    });

    test('reports and throws a creation the library refuses', () async {
      store().failures['createRegion'] = const mln.MaplibreException(
        mln.Status.invalidArgument,
        'offline region bounds are invalid',
      );
      final events = <DownloadRegionStatus>[];
      await expectLater(
        platform.downloadOfflineRegion(area, onEvent: events.add),
        throwsA(
          platformError(
            'INVALID_REGION_DEFINITION',
            'offline region bounds are invalid',
          ),
        ),
      );
      expect(events, [errorEvent('INVALID_REGION_DEFINITION')]);
    });

    test('replaces a stored region of the same area', () async {
      final first = <DownloadRegionStatus>[];
      await platform.downloadOfflineRegion(area, onEvent: first.add);
      final second = await platform.downloadOfflineRegion(area);
      expect(first.last, errorEvent('REGION_REPLACED'));
      expect(store().regions.keys, [second.id]);
      expect(second.id, isNot(1));
      // A status the library sent before the replacement is dropped.
      final events = first.length;
      final calls = store().calls.length;
      store().onStatus(1, status(completed: 10));
      await settle();
      expect(first, hasLength(events));
      expect(store().calls, hasLength(calls));
    });

    test('keeps a stored region of another area', () async {
      final first = <DownloadRegionStatus>[];
      await platform.downloadOfflineRegion(area, onEvent: first.add);
      final LatLngBounds(:southwest, :northeast) = area.bounds;
      OfflineRegionDefinition like({
        String? mapStyleUrl,
        double? minZoom,
        double? maxZoom,
        bool includeIdeographs = false,
        LatLng? sw,
        LatLng? ne,
      }) => OfflineRegionDefinition(
        bounds: LatLngBounds(
          southwest: sw ?? southwest,
          northeast: ne ?? northeast,
        ),
        mapStyleUrl: mapStyleUrl ?? area.mapStyleUrl,
        minZoom: minZoom ?? area.minZoom,
        maxZoom: maxZoom ?? area.maxZoom,
        includeIdeographs: includeIdeographs,
      );
      // Each differs from the first area in one field only.
      final others = [
        like(mapStyleUrl: 'https://example.com/other.json'),
        like(includeIdeographs: true),
        like(minZoom: 1),
        like(maxZoom: 11),
        like(sw: LatLng(0, southwest.longitude)),
        like(sw: LatLng(southwest.latitude, 1)),
        like(ne: LatLng(5, northeast.longitude)),
        like(ne: LatLng(northeast.latitude, 6)),
      ];
      for (final other in others) {
        await platform.downloadOfflineRegion(other);
      }
      expect(store().regions, hasLength(1 + others.length));
      expect(store().regions, contains(1));
      await settle();
      expect(first, isNotEmpty);
      expect(first, everyElement(isA<InProgress>()));
    });

    test('takes onEvent only in the root isolate', () async {
      native.isRootIsolate = false;
      await expectLater(
        platform.downloadOfflineRegion(area, onEvent: (_) {}),
        throwsA(isA<UnsupportedError>()),
      );
      await platform.downloadOfflineRegion(area);
    });
  });

  group('tile count limit', () {
    test('rejects a negative limit', () async {
      await expectLater(
        platform.setOfflineTileCountLimit(-1),
        throwsA(
          platformError('INVALID_ARGUMENT', 'limit must be >= 0 (got -1)'),
        ),
      );
    });

    test('lets a download of any size complete by default', () async {
      final events = <DownloadRegionStatus>[];
      await platform.downloadOfflineRegion(area, onEvent: events.add);
      store().emit(1, status(completed: 10, requiredTiles: 100000));
      expect(events.last, isA<Success>());
    });

    test('ends a download over the limit and deletes its region', () async {
      await platform.setOfflineTileCountLimit(100);
      final events = <DownloadRegionStatus>[];
      await platform.downloadOfflineRegion(area, onEvent: events.add);
      store().emit(1, status(completed: 1, requiredTiles: 101));
      await settle();
      expect(events.last, errorEvent('TILE_COUNT_LIMIT_EXCEEDED'));
      expect(
        (events.last as Error).cause.message,
        'MapLibre tile count limit exceeded: 100',
      );
      expect(store().regions, isEmpty);
    });

    test('applies a lower limit to a running download at once', () async {
      final events = <DownloadRegionStatus>[];
      await platform.downloadOfflineRegion(area, onEvent: events.add);
      store().emit(1, status(completed: 1, requiredTiles: 500));
      await platform.setOfflineTileCountLimit(400);
      await settle();
      expect(events.last, errorEvent('TILE_COUNT_LIMIT_EXCEEDED'));
      expect(store().regions, isEmpty);
    });

    test(
      'keeps a paused download under a lower limit until it resumes',
      () async {
        final events = <DownloadRegionStatus>[];
        await platform.downloadOfflineRegion(area, onEvent: events.add);
        await settle();
        store().emit(1, status(completed: 1, requiredTiles: 500));
        await platform.pauseOfflineRegionDownload(1);
        // The status of the pause arrives.
        await settle();
        await platform.setOfflineTileCountLimit(400);
        await settle();
        expect(events, isNot(contains(isA<Error>())));
        expect(store().regions, contains(1));
        expect(store().regions[1]!.active, isFalse);

        await platform.resumeOfflineRegionDownload(1);
        // The status of the start holds no tile count yet.
        await settle();
        expect(store().regions, contains(1));
        store().emit(1, status(completed: 1, requiredTiles: 500));
        await settle();
        expect(events.last, errorEvent('TILE_COUNT_LIMIT_EXCEEDED'));
        expect(store().regions, isEmpty);
      },
    );

    // The library reports the pause after the call returns, so its last
    // status still reads active when the limit changes.
    test('keeps a download paused just before the limit drops', () async {
      final events = <DownloadRegionStatus>[];
      await platform.downloadOfflineRegion(area, onEvent: events.add);
      await settle();
      store().emit(1, status(completed: 1, requiredTiles: 500));
      await settle();
      await platform.pauseOfflineRegionDownload(1);
      await platform.setOfflineTileCountLimit(400);
      await settle();
      expect(events, isNot(contains(isA<Error>())));
      expect(store().regions, contains(1));
    });

    test(
      'stops a region resumed without a download call and keeps it',
      () async {
        await platform.setOfflineTileCountLimit(100);
        final id = store().add(
          nativeDefinition(area, 1),
          status: status(completed: 1, requiredTiles: 50, active: false),
        );
        await platform.resumeOfflineRegionDownload(id);
        expect(store().regions[id]!.active, isTrue);
        store().emit(id, status(completed: 2, requiredTiles: 150));
        await settle();
        expect(store().regions[id]!.active, isFalse);
        expect(store().regions, contains(id));
      },
    );

    test('does not resume a region already over the limit', () async {
      await platform.setOfflineTileCountLimit(100);
      final id = store().add(
        nativeDefinition(area, 1),
        status: status(completed: 1, requiredTiles: 150, active: false),
      );
      await platform.resumeOfflineRegionDownload(id);
      expect(store().regions[id]!.active, isFalse);
    });
  });

  group('pause and resume', () {
    test('a followed download keeps reporting after a resume', () async {
      final events = <DownloadRegionStatus>[];
      await platform.downloadOfflineRegion(area, onEvent: events.add);
      await platform.pauseOfflineRegionDownload(1);
      expect(store().regions[1]!.active, isFalse);
      await platform.resumeOfflineRegionDownload(1);
      expect(store().regions[1]!.active, isTrue);
      store().emit(1, status(completed: 10));
      expect(events.last, isA<Success>());
    });

    test('a missing region is REGION_NOT_FOUND', () async {
      await expectLater(
        platform.pauseOfflineRegionDownload(9),
        throwsA(
          platformError(
            'REGION_NOT_FOUND',
            'There is no offline region with id 9.',
          ),
        ),
      );
      await expectLater(
        platform.resumeOfflineRegionDownload(9),
        throwsA(platformError('REGION_NOT_FOUND')),
      );
    });

    test('resume leaves a complete region as it is', () async {
      final id = store().add(
        nativeDefinition(area, 1),
        status: status(completed: 10, active: false),
      );
      await platform.resumeOfflineRegionDownload(id);
      expect(store().regions[id]!.active, isFalse);
    });

    test('a pause while a resume looks the region up wins', () async {
      final id = store().add(
        nativeDefinition(area, 1),
        status: status(completed: 1, active: false),
      );
      final resume = platform.resumeOfflineRegionDownload(id);
      await platform.pauseOfflineRegionDownload(id);
      await resume;
      expect(store().regions[id]!.active, isFalse);
    });
  });

  group('status, metadata and delete', () {
    test('getOfflineRegionStatus reads the counts', () async {
      final id = store().add(
        nativeDefinition(area, 1),
        status: status(completed: 5, required: 20),
      );
      final value = await platform.getOfflineRegionStatus(id);
      expect(value.downloadProgress, 25.0);
      expect(value.isComplete, isFalse);
      await expectLater(
        platform.getOfflineRegionStatus(42),
        throwsA(platformError('REGION_NOT_FOUND')),
      );
    });

    test('updateOfflineRegionMetadata stores JSON', () async {
      final region = await platform.downloadOfflineRegion(area);
      final updated = await platform.updateOfflineRegionMetadata(region.id, {
        'b': Uint8List.fromList([1]),
      });
      expect(updated.metadata, {
        'b': [1],
      });
      await expectLater(
        platform.updateOfflineRegionMetadata(42, {}),
        throwsA(platformError('REGION_NOT_FOUND')),
      );
      await expectLater(
        platform.updateOfflineRegionMetadata(region.id, {'n': double.nan}),
        throwsA(platformError('INVALID_ARGUMENT')),
      );
    });

    test('deleteOfflineRegion ends the download with REGION_DELETED', () async {
      final events = <DownloadRegionStatus>[];
      await platform.downloadOfflineRegion(area, onEvent: events.add);
      await platform.deleteOfflineRegion(1);
      expect(events.last, errorEvent('REGION_DELETED'));
      expect(store().regions, isEmpty);
      // A status the library sent before the delete is dropped.
      final reported = events.length;
      final calls = store().calls.length;
      store().onStatus(1, status(completed: 10));
      await settle();
      expect(events, hasLength(reported));
      expect(store().calls, hasLength(calls));
      await expectLater(
        platform.deleteOfflineRegion(1),
        throwsA(platformError('REGION_NOT_FOUND')),
      );
    });

    test('resetOfflineDatabase ends every download', () async {
      final events = <DownloadRegionStatus>[];
      await platform.downloadOfflineRegion(area, onEvent: events.add);
      await platform.resetOfflineDatabase();
      expect(events.last, errorEvent('DATABASE_RESET'));
      expect(store().regions, isEmpty);
      store().failures['resetDatabase'] = const mln.MaplibreException(
        mln.Status.nativeError,
        'locked',
      );
      await expectLater(
        platform.resetOfflineDatabase(),
        throwsA(platformError('OFFLINE_DATABASE_ERROR', 'locked')),
      );
    });

    test('getListOfRegions lists every region', () async {
      await platform.downloadOfflineRegion(area, metadata: {'a': 1});
      final regions = await platform.getListOfRegions();
      expect(regions.single.metadata, {'a': 1});
      store().failures['listRegions'] = const mln.MaplibreException(
        mln.Status.nativeError,
        'no database',
      );
      await expectLater(
        platform.getListOfRegions(),
        throwsA(platformError('OFFLINE_DATABASE_ERROR', 'no database')),
      );
    });
  });

  group('ambient cache', () {
    test('maps failures to AMBIENT_CACHE_ERROR', () async {
      await platform.clearAmbientCache();
      store().failures['clearAmbientCache'] = const mln.MaplibreException(
        mln.Status.nativeError,
        'busy',
      );
      await expectLater(
        platform.clearAmbientCache(),
        throwsA(platformError('AMBIENT_CACHE_ERROR', 'busy')),
      );
    });

    test(
      'invalidates the cache and maps failures to AMBIENT_CACHE_ERROR',
      () async {
        await platform.invalidateAmbientCache();
        expect(store().calls, contains('invalidateAmbientCache()'));
        store().failures['invalidateAmbientCache'] =
            const mln.MaplibreException(mln.Status.nativeError, 'busy');
        await expectLater(
          platform.invalidateAmbientCache(),
          throwsA(platformError('AMBIENT_CACHE_ERROR', 'busy')),
        );
      },
    );

    test('rejects a negative size', () async {
      await platform.setMaximumAmbientCacheSize(0);
      await expectLater(
        platform.setMaximumAmbientCacheSize(-1),
        throwsA(platformError('INVALID_ARGUMENT')),
      );
    });
  });

  group('plugin-wide settings', () {
    test('setOfflineMaxConcurrentRequests only checks its arguments', () async {
      await platform.setOfflineMaxConcurrentRequests(
        maxRequests: 4,
        maxRequestsPerHost: 2,
      );
      await expectLater(
        platform.setOfflineMaxConcurrentRequests(maxRequestsPerHost: 0),
        throwsA(platformError('INVALID_ARGUMENT')),
      );
      expect(store().calls, isEmpty);
    });

    test('setHttpHeaders leaves out blank names and values', () async {
      await platform.setHttpHeaders({'A': '1', ' ': '2', 'B': ' '});
      expect(native.headers, {'A': '1'});
    });

    test('setOffline switches the network', () async {
      await platform.setOffline(true);
      expect(native.offline, isTrue);
      await platform.setOffline(false);
      expect(native.offline, isFalse);
    });

    test('setOffline switches the network on desktop', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await platform.setOffline(true);
      expect(native.offline, isTrue);
    });

    test('setOffline is unsupported on iOS, as with the SDK', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await expectLater(platform.setOffline(true), throwsUnsupportedError);
      expect(native.offline, isNot(isTrue));
    });

    test('getOfflineDatabasePath is the shared database', () async {
      expect(await platform.getOfflineDatabasePath(), native.databasePath);
    });
  });

  group('files', () {
    late Directory directory;
    setUp(() {
      directory = Directory.systemTemp.createTempSync('ffi_global_test');
      native.databasePath = '${directory.path}/mbgl-offline.db';
    });
    tearDown(() => directory.deleteSync(recursive: true));

    test('installOfflineMapTiles copies a file over the database', () async {
      final source = File('${directory.path}/tiles.db')
        ..writeAsBytesSync([1, 2, 3]);
      File(native.databasePath).writeAsBytesSync([9, 9, 9, 9, 9]);
      await platform.installOfflineMapTiles(source.path);
      expect(File(native.databasePath).readAsBytesSync(), [1, 2, 3]);
    });

    test('installOfflineMapTiles copies an asset', () async {
      native.assets['assets/tiles.db'] = Uint8List.fromList([4, 5]);
      await platform.installOfflineMapTiles('assets/tiles.db');
      expect(File(native.databasePath).readAsBytesSync(), [4, 5]);
    });

    test('installOfflineMapTiles reads a Windows path from disk', () async {
      // Each path is also an asset key, so a lookup as an asset would
      // install it rather than fail.
      for (final path in [
        r'C:\nowhere\tiles.db',
        'C:/nowhere/tiles.db',
        r'\\nowhere.invalid\share\tiles.db',
      ]) {
        native.assets[path] = Uint8List.fromList([4, 5]);
        await expectLater(
          platform.installOfflineMapTiles(path),
          throwsA(
            platformError(
              'INVALID_ARGUMENT',
              'No offline tiles database at $path',
            ),
          ),
          reason: path,
        );
      }
      expect(File(native.databasePath).existsSync(), isFalse);
    });

    test('installOfflineMapTiles rejects a missing file or asset', () async {
      await expectLater(
        platform.installOfflineMapTiles('${directory.path}/none.db'),
        throwsA(
          platformError(
            'INVALID_ARGUMENT',
            'No offline tiles database at ${directory.path}/none.db',
          ),
        ),
      );
      await expectLater(
        platform.installOfflineMapTiles('assets/none.db'),
        throwsA(platformError('INVALID_ARGUMENT')),
      );
    });

    test('mergeOfflineRegions needs a readable file', () async {
      await expectLater(
        platform.mergeOfflineRegions('${directory.path}/none.db'),
        throwsA(
          platformError(
            'OFFLINE_DATABASE_ERROR',
            'Secondary database needs to be located in a readable path.',
          ),
        ),
      );
      final side = File('${directory.path}/side.db')..writeAsBytesSync([0]);
      expect(await platform.mergeOfflineRegions(side.path), isEmpty);
      expect(store().calls.last, 'mergeRegions(${side.path})');
      store().failures['mergeRegions'] = const mln.MaplibreException(
        mln.Status.invalidArgument,
        'not a database',
      );
      await expectLater(
        platform.mergeOfflineRegions(side.path),
        throwsA(platformError('OFFLINE_DATABASE_ERROR', 'not a database')),
      );
    });
  });

  test('preWarm loads the library', () async {
    await platform.preWarm();
    expect(native.preWarmed, isTrue);
    await platform.ensureLibraryLoaded();
  });
}
