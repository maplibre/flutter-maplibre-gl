import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:maplibre_gl_native/src/global/global_native.dart';
import 'package:maplibre_gl_native/src/global/offline_codec.dart';
import 'package:maplibre_gl_native/src/global/offline_download.dart';
import 'package:maplibre_gl_platform_interface/download_region_status.dart'
    as download;
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// The [MapLibreGlobalPlatform] of the FFI engine: the plugin-wide calls,
/// offline regions included, through the MapLibre Native C library.
///
/// It answers as the Android backend of `maplibre_gl` does: the same region,
/// status and event formats, the same [PlatformException] codes and messages,
/// and the same handling of edge cases. The offline calls run on a runtime of
/// their own, created on first use, on the database file the maps share.
final class FfiGlobalPlatform extends MapLibreGlobalPlatform {
  FfiGlobalPlatform({@visibleForTesting GlobalNative? native})
    : _native = native ?? FfiGlobalNative() {
    // Opens no runtime yet: the store creates it on its first call.
    _store = _native.openOfflineStore(_onStatus);
  }

  final GlobalNative _native;
  late final OfflineStore _store;

  /// The downloads this platform follows, by region id.
  final Map<int, TrackedDownload> _downloads = {};

  /// The regions a resume is looking up, before it starts them. A pause in
  /// the meantime takes the region out, so the resume does not start a
  /// download the pause stopped.
  final Set<int> _pendingResumes = {};

  int? _tileCountLimit = defaultTileCountLimit;

  @override
  Future<void> preWarm() => _native.preWarm();

  @override
  Future<void> ensureLibraryLoaded() async {
    // Nothing to load: the library ships inside the app.
  }

  @override
  Future<void> installOfflineMapTiles(String tilesDb) async {
    final destination = File(_native.databasePath);
    if (!_isAbsolutePath(tilesDb)) {
      final ByteData data;
      try {
        data = await _native.loadAsset(tilesDb);
      } catch (_) {
        throw _noTilesDatabase(tilesDb);
      }
      await _installing(
        tilesDb,
        () => destination.writeAsBytes(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          flush: true,
        ),
      );
      return;
    }
    final RandomAccessFile input;
    try {
      input = await File(tilesDb).open();
    } on FileSystemException {
      throw _noTilesDatabase(tilesDb);
    }
    try {
      await _installing(tilesDb, () async {
        // Written over in place, as Android does, rather than replaced.
        final output = await destination.open(mode: FileMode.write);
        try {
          while (true) {
            final chunk = await input.read(64 * 1024);
            if (chunk.isEmpty) break;
            await output.writeFrom(chunk);
          }
          await output.flush();
        } finally {
          await output.close();
        }
      });
    } finally {
      await input.close();
    }
  }

  /// Whether [path] is absolute on POSIX or on Windows, whatever the host:
  /// `/x`, `C:\x`, `C:/x`, a UNC `\\server\share` or a rooted `\x`.
  /// Anything else is an asset key.
  static bool _isAbsolutePath(String path) =>
      path.startsWith('/') ||
      path.startsWith(r'\') ||
      RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path);

  static PlatformException _noTilesDatabase(String tilesDb) =>
      PlatformException(
        code: OfflineErrors.invalidArgument,
        message: 'No offline tiles database at $tilesDb',
      );

  static Future<void> _installing(
    String tilesDb,
    Future<void> Function() copy,
  ) async {
    try {
      await copy();
    } on FileSystemException catch (e) {
      throw PlatformException(
        code: OfflineErrors.offlineDatabaseError,
        message:
            'Could not install the offline tiles from $tilesDb: '
            '${_fileError(e)}',
      );
    }
  }

  static String _fileError(FileSystemException e) =>
      e.osError == null ? e.message : '${e.message}: ${e.osError!.message}';

  /// Forces the library offline, or lets it use the network again.
  ///
  /// As on Android, `false` hands the state back to the system's
  /// connectivity. A request made without a network fails as it would on
  /// Android.
  ///
  /// Rejected on iOS, as with the SDK engine: the MapLibre iOS SDK has no
  /// offline switch, so an app sees the same answer whatever the engine.
  @override
  Future<void> setOffline(bool offline) {
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      return Future.error(
        UnsupportedError(
          'setOffline is not available on iOS because the MapLibre SDK there '
          'has no offline switch. It is supported on Android and desktop.',
        ),
      );
    }
    return _setOffline(offline);
  }

  Future<void> _setOffline(bool offline) => _call(
    OfflineErrors.error,
    () async => _native.setNetworkOffline(offline),
  );

  /// Sends [headers] with every request of every map. As on Android, a
  /// header with a blank name is skipped and one with a blank value is not
  /// sent.
  @override
  Future<void> setHttpHeaders(Map<String, String> headers) =>
      _native.setHttpHeaders({
        for (final MapEntry(:key, :value) in headers.entries)
          if (key.trim().isNotEmpty && value.trim().isNotEmpty) key: value,
      });

  @override
  Future<List<OfflineRegion>> mergeOfflineRegions(String path) async {
    final source = File(path);
    // The Android SDK merges a file it can write in place, since the merge
    // may upgrade its schema, and a copy of a file it can only read.
    final String mergePath;
    Directory? copyDirectory;
    if (await _canOpen(source, FileMode.append)) {
      mergePath = path;
    } else if (await _canOpen(source, FileMode.read)) {
      try {
        copyDirectory = await Directory.systemTemp.createTemp('mbgl-merge');
        mergePath = '${copyDirectory.path}/${source.uri.pathSegments.last}';
        await source.copy(mergePath);
      } on FileSystemException catch (e) {
        await copyDirectory?.delete(recursive: true);
        throw PlatformException(
          code: OfflineErrors.offlineDatabaseError,
          message: _fileError(e),
        );
      }
    } else {
      throw PlatformException(
        code: OfflineErrors.offlineDatabaseError,
        message: 'Secondary database needs to be located in a readable path.',
      );
    }
    try {
      return await _call(
        OfflineErrors.offlineDatabaseError,
        () async => (await _store.mergeRegions(
          mergePath,
        )).map(regionFromNative).toList(),
      );
    } finally {
      await copyDirectory?.delete(recursive: true);
    }
  }

  /// Whether [file] is a file that opens in [mode]. Opening it to append
  /// changes nothing in it.
  static Future<bool> _canOpen(File file, FileMode mode) async {
    if (!file.existsSync()) return false;
    try {
      await (await file.open(mode: mode)).close();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  @override
  Future<String?> getOfflineDatabasePath() async => _native.databasePath;

  @override
  Future<List<OfflineRegion>> getListOfRegions() => _call(
    OfflineErrors.offlineDatabaseError,
    () async => (await _store.listRegions()).map(regionFromNative).toList(),
  );

  @override
  Future<OfflineRegion> updateOfflineRegionMetadata(
    int id,
    Map<String, dynamic> metadata,
  ) async {
    final bytes = encodeMetadata(jsonMetadata(metadata));
    return _call(
      OfflineErrors.offlineDatabaseError,
      () async => regionFromNative(await _store.updateMetadata(id, bytes)),
      regionId: id,
    );
  }

  /// Caps the tiles a region downloaded by [downloadOfflineRegion] may need.
  ///
  /// The library has no such limit, so this emulates the one of the Android
  /// SDK. A download whose status shows more tiles than [limit], required or
  /// completed, ends with a `TILE_COUNT_LIMIT_EXCEEDED` [download.Error] and
  /// its region is deleted, as on Android. A region resumed without a
  /// download call of this session stops and is kept. A limit set while
  /// downloads run applies to them at once.
  ///
  /// The required count is known once the style and its sources have loaded,
  /// so a download that is too big stops early, where Android stops when the
  /// stored tiles reach the limit. There is no limit until one is set: see
  /// [defaultTileCountLimit].
  ///
  /// Throws INVALID_ARGUMENT for a negative [limit].
  @override
  Future<void> setOfflineTileCountLimit(int limit) async {
    checkTileCountLimit(limit);
    _tileCountLimit = limit;
    for (final tracked in _downloads.values.toList()) {
      final step = tracked.checkLimit(limit);
      if (step is ExceedTileLimit) _onTileLimit(tracked, step.limit);
    }
  }

  /// Checks the limits as Android does, then does nothing: the library has
  /// no setting for its concurrent requests, so it keeps its own limits.
  ///
  /// Throws INVALID_ARGUMENT for a value below 1 or above the largest 32-bit
  /// integer, [maxRequests] first.
  @override
  Future<void> setOfflineMaxConcurrentRequests({
    int? maxRequests,
    int? maxRequestsPerHost,
  }) async => checkMaxConcurrentRequests(maxRequests, maxRequestsPerHost);

  @override
  Future<void> pauseOfflineRegionDownload(int id) async {
    if (_downloads[id] case final tracked?) {
      // Android pauses a followed download without looking it up.
      tracked.paused = true;
      await _quietly(() => _store.setDownloadState(id, active: false));
      return;
    }
    // A resume still looking the region up must not start it after this.
    _pendingResumes.remove(id);
    await _call(
      OfflineErrors.offlineDatabaseError,
      () => _store.setDownloadState(id, active: false),
      regionId: id,
    );
  }

  @override
  Future<void> resumeOfflineRegionDownload(int id) async {
    if (_downloads[id] case final tracked?) {
      tracked.paused = false;
      await _quietly(() => _activate(id));
      return;
    }
    // No download of this session follows the region: it was paused before
    // the app restarted, merged in, or its download ended.
    _pendingResumes.add(id);
    final mln.OfflineRegionStatus status;
    try {
      status = await _store.getStatus(id);
    } catch (error, stack) {
      _pendingResumes.remove(id);
      throw nativeFailure(
        OfflineErrors.offlineDatabaseError,
        error,
        stack,
        regionId: id,
      );
    }
    // Paused meanwhile, complete, started by another resume, or over the
    // tile count limit, which would stop it right away on Android.
    final stillWanted = _pendingResumes.remove(id);
    if (!stillWanted ||
        isStatusComplete(status) ||
        _downloads.containsKey(id) ||
        exceedsTileCountLimit(status, _tileCountLimit)) {
      return;
    }
    final tracked = _downloads[id] = TrackedDownload(id, followed: false);
    try {
      await _activate(id);
    } catch (error, stack) {
      _untrack(tracked);
      throw nativeFailure(
        OfflineErrors.offlineDatabaseError,
        error,
        stack,
        regionId: id,
      );
    }
  }

  @override
  Future<OfflineRegionStatus> getOfflineRegionStatus(int id) => _call(
    OfflineErrors.offlineDatabaseError,
    () async => statusFromNative(await _store.getStatus(id)),
    regionId: id,
  );

  @override
  Future<void> deleteOfflineRegion(int id) async {
    _pendingResumes.remove(id);
    final tracked = _downloads[id];
    if (tracked != null) {
      _endWith(
        tracked,
        OfflineErrors.regionDeleted,
        'Region was deleted before the download completed',
      );
      await _stop(id);
    }
    await _call(
      OfflineErrors.offlineDatabaseError,
      () => _store.deleteRegion(id),
      regionId: id,
    );
  }

  @override
  Future<void> clearAmbientCache() =>
      _call(OfflineErrors.ambientCacheError, _store.clearAmbientCache);

  /// Makes the ambient cache stale, for the controller's
  /// `invalidateAmbientCache`: maps check each resource with the server when
  /// they next use it, as with the SDKs.
  Future<void> invalidateAmbientCache() =>
      _call(OfflineErrors.ambientCacheError, _store.invalidateAmbientCache);

  @override
  Future<void> setMaximumAmbientCacheSize(int bytes) async {
    checkAmbientCacheSize(bytes);
    await _call(
      OfflineErrors.ambientCacheError,
      () => _store.setMaximumAmbientCacheSize(bytes),
    );
  }

  @override
  Future<void> resetOfflineDatabase() async {
    final downloads = _downloads.values.toList();
    for (final tracked in downloads) {
      _endWith(
        tracked,
        OfflineErrors.databaseReset,
        'Offline database was reset before the download completed',
      );
    }
    _pendingResumes.clear();
    await Future.wait(downloads.map((tracked) => _stop(tracked.regionId)));
    await _call(OfflineErrors.offlineDatabaseError, _store.resetDatabase);
  }

  /// Downloads the region of [definition], replacing a stored region of the
  /// same area, and completes with it once it is created.
  ///
  /// [onEvent] receives `InProgress(0.0)`, then the progress at most every
  /// 100 ms, then [download.Success] or a [download.Error]. A failed
  /// creation reports INVALID_REGION_DEFINITION to [onEvent] and throws it.
  @override
  Future<OfflineRegion> downloadOfflineRegion(
    OfflineRegionDefinition definition, {
    Map<String, dynamic> metadata = const {},
    void Function(download.DownloadRegionStatus event)? onEvent,
  }) async {
    checkRegionDefinition(definition);
    final json = jsonMetadata(metadata);
    // Kept for parity with Android, whose events reach only the root
    // isolate.
    if (onEvent != null && !_native.isRootIsolate) {
      throw UnsupportedError(
        'downloadOfflineRegion cannot take onEvent outside the root '
        'isolate: download events reach only the root isolate. Leave '
        'onEvent out and follow the download with getOfflineRegionStatus.',
      );
    }
    final native = nativeDefinition(definition, _native.pixelRatio);
    final bytes = encodeMetadata(json);
    await _replaceSameArea(native);
    final mln.OfflineRegionInfo info;
    try {
      info = await _store.createRegion(native, bytes);
    } catch (error) {
      _failCreation(
        error is mln.MaplibreException ? nativeMessage(error) : '$error',
        onEvent,
      );
    }
    // Followed before it starts, so a pause or resume that comes first finds
    // it.
    final tracked = _downloads[info.id] = TrackedDownload(
      info.id,
      followed: true,
      onEvent: onEvent,
    );
    try {
      await _activate(info.id);
    } catch (error, stack) {
      // A delete or reset that came meanwhile already ended the download.
      if (!tracked.ended) {
        _untrack(tracked);
        throw nativeFailure(OfflineErrors.error, error, stack);
      }
    }
    // Android reports the start after it answers the call.
    Timer.run(tracked.reportStart);
    return regionFromNative(info);
  }

  /// Reports INVALID_REGION_DEFINITION to [onEvent] and throws it, as
  /// Android does when the SDK cannot create the region.
  static Never _failCreation(
    String message,
    void Function(download.DownloadRegionStatus event)? onEvent,
  ) {
    final error = PlatformException(
      code: OfflineErrors.invalidRegionDefinition,
      message: message,
    );
    // Reported as a download would: a listener that throws does not change
    // the error of the call.
    deliverDownloadEvent(onEvent, download.Error(error));
    throw error;
  }

  /// Deletes the stored region of the same area as [definition], if any, so
  /// a new download replaces it rather than adding a duplicate. A download
  /// of that region ends with REGION_REPLACED. Failures only skip this, as
  /// on Android.
  Future<void> _replaceSameArea(mln.OfflineRegionDefinition definition) async {
    final List<mln.OfflineRegionInfo> regions;
    try {
      regions = await _store.listRegions();
    } catch (error) {
      debugPrint('maplibre_gl_native: listing regions failed: $error');
      return;
    }
    final duplicate = regions
        .where((region) => sameArea(region.definition, definition))
        .firstOrNull;
    if (duplicate == null) return;
    final id = duplicate.id;
    final tracked = _downloads[id];
    if (tracked != null) {
      _endWith(
        tracked,
        OfflineErrors.regionReplaced,
        'Region was replaced by a new download of the same area',
      );
      await _stop(id);
    }
    try {
      await _store.deleteRegion(id);
    } catch (error) {
      debugPrint(
        'maplibre_gl_native: removing duplicate region failed: $error',
      );
    }
  }

  /// Handles the [status] the library reports for the region [regionId].
  void _onStatus(int regionId, mln.OfflineRegionStatus status) {
    final tracked = _downloads[regionId];
    if (tracked == null) return;
    final step = tracked.onStatus(
      status,
      now: _native.now,
      tileCountLimit: _tileCountLimit,
    );
    switch (step) {
      case IgnoreStatus():
        return;
      case ReportProgress(:final event):
        tracked.report(event);
      case FinishDownload():
        _untrack(tracked);
        tracked.report(download.Success());
        unawaited(_stop(regionId));
      case ExceedTileLimit(:final limit):
        _onTileLimit(tracked, limit);
    }
  }

  /// Stops [tracked] over the tile count [limit]. A followed download
  /// reports TILE_COUNT_LIMIT_EXCEEDED and loses its region; any other only
  /// stops, as on Android.
  void _onTileLimit(TrackedDownload tracked, int limit) {
    final id = tracked.regionId;
    _untrack(tracked);
    if (!tracked.followed) {
      unawaited(_stop(id));
      return;
    }
    tracked.report(
      download.Error(
        PlatformException(
          code: OfflineErrors.tileCountLimitExceeded,
          message: 'MapLibre tile count limit exceeded: $limit',
        ),
      ),
    );
    _pendingResumes.remove(id);
    unawaited(_stop(id).then((_) => _quietly(() => _store.deleteRegion(id))));
  }

  /// Ends [tracked] and reports a [download.Error] with [code] and [message]
  /// if it is followed.
  void _endWith(TrackedDownload tracked, String code, String message) {
    _untrack(tracked);
    if (!tracked.followed) return;
    tracked.report(
      download.Error(PlatformException(code: code, message: message)),
    );
  }

  void _untrack(TrackedDownload tracked) {
    tracked.end();
    if (identical(_downloads[tracked.regionId], tracked)) {
      _downloads.remove(tracked.regionId);
    }
  }

  /// Observes the region [id] and starts its download.
  Future<void> _activate(int id) async {
    await _store.setObserved(id, observed: true);
    await _store.setDownloadState(id, active: true);
  }

  /// Pauses the download of the region [id] and stops observing it. The
  /// region may be gone, so failures are ignored.
  Future<void> _stop(int id) => _quietly(() async {
    await _store.setDownloadState(id, active: false);
    await _store.setObserved(id, observed: false);
  });

  static Future<void> _quietly(Future<void> Function() body) async {
    try {
      await body();
    } catch (error) {
      debugPrint('maplibre_gl_native: offline call failed: $error');
    }
  }

  /// Runs [body], answering its failures as Android does: see
  /// [nativeFailure].
  static Future<T> _call<T>(
    String code,
    Future<T> Function() body, {
    int? regionId,
  }) async {
    try {
      return await body();
    } catch (error, stack) {
      throw nativeFailure(code, error, stack, regionId: regionId);
    }
  }
}
