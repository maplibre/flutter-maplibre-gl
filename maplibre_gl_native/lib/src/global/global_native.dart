import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:maplibre_gl_native/src/native_runtimes.dart';
import 'package:maplibre_gl_native/src/platform/native_platform.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// Receives the download status of an observed offline region.
typedef OfflineStatusListener =
    void Function(int regionId, mln.OfflineRegionStatus status);

/// The offline database calls of the library, which fail with a
/// [mln.MaplibreException]. A missing region fails with
/// [mln.Status.notFound].
abstract interface class OfflineStore {
  Future<List<mln.OfflineRegionInfo>> listRegions();

  Future<mln.OfflineRegionInfo> createRegion(
    mln.OfflineRegionDefinition definition,
    Uint8List metadata,
  );

  Future<mln.OfflineRegionInfo> updateMetadata(int id, Uint8List metadata);

  Future<void> deleteRegion(int id);

  Future<mln.OfflineRegionStatus> getStatus(int id);

  /// Starts or pauses the download of the region [id].
  Future<void> setDownloadState(int id, {required bool active});

  /// Starts or stops the status events of the region [id].
  Future<void> setObserved(int id, {required bool observed});

  Future<List<mln.OfflineRegionInfo>> mergeRegions(String path);

  Future<void> clearAmbientCache();

  /// Makes the ambient cache stale: maps check each resource with the
  /// server when they next use it.
  Future<void> invalidateAmbientCache();

  Future<void> setMaximumAmbientCacheSize(int bytes);

  /// Deletes every region and the ambient cache.
  Future<void> resetDatabase();
}

/// What the global calls need from the device and the native library, so
/// tests can run them without either.
abstract interface class GlobalNative {
  /// Loads and initializes the native library.
  Future<void> preWarm();

  /// The offline database, reporting the statuses of observed regions to
  /// [onStatus].
  OfflineStore openOfflineStore(OfflineStatusListener onStatus);

  /// Forces the library offline, or hands the network state back to the
  /// system's connectivity.
  void setNetworkOffline(bool offline);

  /// Sends [headers] with every request of every runtime.
  Future<void> setHttpHeaders(Map<String, String> headers);

  /// The absolute path of the database file.
  String get databasePath;

  /// The pixel ratio of the screen, for the images of offline regions.
  double get pixelRatio;

  /// Whether this is the isolate Flutter runs the app in.
  bool get isRootIsolate;

  /// The bytes of the Flutter asset [key]. Fails when there is none.
  Future<ByteData> loadAsset(String key);

  /// A monotonic clock, for spacing out progress events.
  Duration get now;
}

/// The [GlobalNative] of the device: the MapLibre Native C library through
/// `maplibre_native_ffi`.
final class FfiGlobalNative implements GlobalNative {
  final _clock = Stopwatch()..start();

  @override
  Future<void> preWarm() async => NativePlatform.current.initialize();

  @override
  OfflineStore openOfflineStore(OfflineStatusListener onStatus) =>
      RuntimeOfflineStore(onStatus);

  @override
  void setNetworkOffline(bool offline) => mln.setNetworkMode(
    offline ? mln.NetworkMode.offline : mln.NetworkMode.automatic,
  );

  @override
  Future<void> setHttpHeaders(Map<String, String> headers) =>
      NativeRuntimes.setHttpHeaders(headers);

  @override
  String get databasePath => NativeRuntimes.databasePath;

  @override
  double get pixelRatio {
    final dispatcher = PlatformDispatcher.instance;
    return dispatcher.implicitView?.devicePixelRatio ??
        (dispatcher.displays.isEmpty
            ? 1.0
            : dispatcher.displays.first.devicePixelRatio);
  }

  @override
  bool get isRootIsolate => ServicesBinding.rootIsolateToken != null;

  @override
  Future<ByteData> loadAsset(String key) => rootBundle.load(key);

  @override
  Duration get now => _clock.elapsed;
}

/// The offline database through a runtime of its own, created on first use
/// and kept for the life of the process, as Android keeps its
/// `OfflineManager`. It shares the database file of the maps.
final class RuntimeOfflineStore implements OfflineStore {
  RuntimeOfflineStore(this._onStatus);

  final OfflineStatusListener _onStatus;
  Future<mln.RuntimeHandle>? _runtime;

  Future<mln.RuntimeHandle> get _handle {
    final runtime = _runtime ??= _open();
    // A runtime that failed to open is tried again on the next call.
    unawaited(
      runtime.then<void>(
        (_) {},
        onError: (Object _) {
          if (identical(_runtime, runtime)) _runtime = null;
        },
      ),
    );
    return runtime;
  }

  Future<mln.RuntimeHandle> _open() async {
    final runtime = await NativeRuntimes.create();
    try {
      await runtime.setEventHandler(
        handler: mln.RuntimeEventHandler(callback: _onEvents),
      );
    } catch (_) {
      await NativeRuntimes.release(runtime);
      rethrow;
    }
    return runtime;
  }

  void _onEvents(List<mln.RuntimeEvent> events) {
    for (final event in events) {
      switch (event.payload) {
        case mln.RuntimeEventPayloadOfflineRegionStatus(:final value):
          _onStatus(value.regionId, value.status);
        case mln.RuntimeEventPayloadOfflineRegionResponseError(:final value):
          // The library requests the resource again later, as the Android
          // SDK does, so the download goes on.
          debugPrint(
            'maplibre_gl_native: offline download error, the library will '
            'retry (${value.reason}): ${event.message}',
          );
        default:
      }
    }
  }

  @override
  Future<List<mln.OfflineRegionInfo>> listRegions() async =>
      (await _handle).listOfflineRegions();

  @override
  Future<mln.OfflineRegionInfo> createRegion(
    mln.OfflineRegionDefinition definition,
    Uint8List metadata,
  ) async => (await _handle).createOfflineRegion(definition, metadata);

  @override
  Future<mln.OfflineRegionInfo> updateMetadata(
    int id,
    Uint8List metadata,
  ) async => (await _handle).updateOfflineRegion(
    id,
    mln.OfflineRegionUpdate(metadata: metadata),
  );

  @override
  Future<void> deleteRegion(int id) async =>
      (await _handle).deleteOfflineRegion(id);

  @override
  Future<mln.OfflineRegionStatus> getStatus(int id) async =>
      (await _handle).getOfflineRegionStatus(id);

  @override
  Future<void> setDownloadState(int id, {required bool active}) async =>
      (await _handle).updateOfflineRegion(
        id,
        mln.OfflineRegionUpdate(
          downloadState: active
              ? mln.OfflineRegionDownloadState.active
              : mln.OfflineRegionDownloadState.inactive,
        ),
      );

  @override
  Future<void> setObserved(int id, {required bool observed}) async =>
      (await _handle).updateOfflineRegion(
        id,
        mln.OfflineRegionUpdate(
          observedEvents: observed
              ? mln.RuntimeEventFlag.offlineRegionStatusChanged |
                    mln.RuntimeEventFlag.offlineRegionResponseError
              : mln.RuntimeEventFlag.none,
        ),
      );

  @override
  Future<List<mln.OfflineRegionInfo>> mergeRegions(String path) async =>
      (await _handle).mergeOfflineRegions(path);

  @override
  Future<void> clearAmbientCache() async => (await _handle)
      .runCacheDatabaseOperation(mln.CacheDatabaseOperation.clear);

  @override
  Future<void> invalidateAmbientCache() async => (await _handle)
      .runCacheDatabaseOperation(mln.CacheDatabaseOperation.invalidate);

  @override
  Future<void> setMaximumAmbientCacheSize(int bytes) async {
    // The runtime opens first, so its errors still fail the call.
    await _handle;
    await NativeRuntimes.setMaximumAmbientCacheSize(bytes);
  }

  @override
  Future<void> resetDatabase() async => (await _handle)
      .runCacheDatabaseOperation(mln.CacheDatabaseOperation.reset);
}
