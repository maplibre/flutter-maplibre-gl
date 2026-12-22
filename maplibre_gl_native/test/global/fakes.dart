import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:maplibre_gl_native/src/global/global_native.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// A stored region of [FakeStore].
final class FakeRegion {
  FakeRegion(this.definition, this.metadata);

  final mln.OfflineRegionDefinition definition;
  Uint8List metadata;
  bool active = false;
  bool observed = false;
  mln.OfflineRegionStatus status = const mln.OfflineRegionStatus(
    requiredResourceCount: 1,
  );
}

/// An in-memory [OfflineStore] that fails as the library does.
final class FakeStore implements OfflineStore {
  FakeStore(this.onStatus);

  final OfflineStatusListener onStatus;
  final regions = <int, FakeRegion>{};
  final calls = <String>[];
  var _nextId = 1;

  /// Thrown by the next call of the named method, once.
  final failures = <String, Exception>{};

  static mln.MaplibreException notFound(int id) =>
      mln.MaplibreException(mln.Status.notFound, 'no offline region $id');

  void _enter(String call) {
    calls.add(call);
    final name = call.split('(').first;
    final failure = failures.remove(name);
    if (failure != null) throw failure;
  }

  FakeRegion _region(int id) => regions[id] ?? (throw notFound(id));

  mln.OfflineRegionInfo info(int id) {
    final region = _region(id);
    return mln.OfflineRegionInfo(
      id: id,
      definition: region.definition,
      metadata: region.metadata,
    );
  }

  /// Adds a region as another app session or a merge would have.
  int add(
    mln.OfflineRegionDefinition definition, {
    Uint8List? metadata,
    mln.OfflineRegionStatus? status,
  }) {
    final id = _nextId++;
    regions[id] = FakeRegion(definition, metadata ?? Uint8List(0));
    if (status != null) regions[id]!.status = status;
    return id;
  }

  /// Reports [status] for the region [id] if it is observed.
  void emit(int id, mln.OfflineRegionStatus status) {
    final region = regions[id];
    if (region == null || !region.observed) return;
    region.status = status;
    onStatus(id, status);
  }

  @override
  Future<List<mln.OfflineRegionInfo>> listRegions() async {
    _enter('listRegions()');
    return [for (final id in regions.keys) info(id)];
  }

  @override
  Future<mln.OfflineRegionInfo> createRegion(
    mln.OfflineRegionDefinition definition,
    Uint8List metadata,
  ) async {
    _enter('createRegion()');
    return info(add(definition, metadata: metadata));
  }

  @override
  Future<mln.OfflineRegionInfo> updateMetadata(
    int id,
    Uint8List metadata,
  ) async {
    _enter('updateMetadata($id)');
    _region(id).metadata = metadata;
    return info(id);
  }

  @override
  Future<void> deleteRegion(int id) async {
    _enter('deleteRegion($id)');
    _region(id);
    regions.remove(id);
  }

  @override
  Future<mln.OfflineRegionStatus> getStatus(int id) async {
    _enter('getStatus($id)');
    return _region(id).status;
  }

  /// Sets the download state and, as the library does, reports the status
  /// of a change later, if the region is still observed then. A start
  /// counts again from the style; a pause keeps the counts.
  @override
  Future<void> setDownloadState(int id, {required bool active}) async {
    _enter('setDownloadState($id, $active)');
    final region = _region(id);
    if (region.active == active) return;
    region.active = active;
    final old = region.status;
    final status = region.status = active
        ? const mln.OfflineRegionStatus(
            downloadState: mln.OfflineRegionDownloadState.active,
            requiredResourceCount: 1,
          )
        : mln.OfflineRegionStatus(
            completedResourceCount: old.completedResourceCount,
            completedResourceSize: old.completedResourceSize,
            completedTileCount: old.completedTileCount,
            requiredTileCount: old.requiredTileCount,
            completedTileSize: old.completedTileSize,
            requiredResourceCount: old.requiredResourceCount,
            requiredResourceCountIsPrecise: old.requiredResourceCountIsPrecise,
            complete: old.complete,
          );
    if (!region.observed) return;
    Timer.run(() {
      if (identical(regions[id], region) && region.observed) {
        onStatus(id, status);
      }
    });
  }

  @override
  Future<void> setObserved(int id, {required bool observed}) async {
    _enter('setObserved($id, $observed)');
    _region(id).observed = observed;
  }

  @override
  Future<List<mln.OfflineRegionInfo>> mergeRegions(String path) async {
    _enter('mergeRegions($path)');
    return const [];
  }

  @override
  Future<void> clearAmbientCache() async => _enter('clearAmbientCache()');

  @override
  Future<void> invalidateAmbientCache() async =>
      _enter('invalidateAmbientCache()');

  @override
  Future<void> setMaximumAmbientCacheSize(int bytes) async =>
      _enter('setMaximumAmbientCacheSize($bytes)');

  @override
  Future<void> resetDatabase() async {
    _enter('resetDatabase()');
    regions.clear();
  }
}

/// A [GlobalNative] without a device or a native library.
final class FakeGlobalNative implements GlobalNative {
  FakeGlobalNative({this.databasePath = '/nowhere/mbgl-offline.db'});

  late FakeStore store;

  bool? offline;
  Map<String, String>? headers;
  var preWarmed = false;
  final assets = <String, Uint8List>{};

  @override
  String databasePath;

  @override
  double pixelRatio = 2;

  @override
  bool isRootIsolate = true;

  @override
  Duration now = Duration.zero;

  @override
  Future<void> preWarm() async => preWarmed = true;

  @override
  OfflineStore openOfflineStore(OfflineStatusListener onStatus) =>
      store = FakeStore(onStatus);

  @override
  void setNetworkOffline(bool offline) => this.offline = offline;

  @override
  Future<void> setHttpHeaders(Map<String, String> headers) async =>
      this.headers = headers;

  @override
  Future<ByteData> loadAsset(String key) async {
    final bytes = assets[key];
    if (bytes == null) throw FlutterError('Unable to load asset: "$key".');
    return ByteData.sublistView(bytes);
  }
}
