import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:maplibre_gl_native/src/platform/native_platform.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart';

/// What every runtime of the process shares: the database file, the HTTP
/// headers, and the list of live runtimes that header changes apply to.
///
/// Each map and the offline manager have a runtime of their own. Runtimes
/// with the same cache path share one database in the C library, so maps
/// cache on disk and show downloaded regions.
abstract final class NativeRuntimes {
  /// The database file, the same one the platform's MapLibre SDK uses
  /// (`<files dir>/mbgl-offline.db` on Android,
  /// `<Application Support>/<bundle id>/.mapbox/cache.db` on iOS), so
  /// switching between the two engines keeps the ambient cache and the
  /// offline regions. Both engines use schema version 6.
  static String get databasePath => NativePlatform.current.databasePath;

  static final Set<RuntimeHandle> _live = {};
  static Map<String, String> _headers = const {};

  /// Creates a runtime on the shared database, with the current headers.
  static Future<RuntimeHandle> create() async {
    NativePlatform.current.initialize();
    final runtime = RuntimeHandle.create(
      options: RuntimeOptions(cachePath: databasePath),
    );
    _live.add(runtime);
    if (_headers.isNotEmpty) await _applyHeaders(runtime);
    if (_maximumAmbientCacheSize case final bytes?) {
      await runtime.setMaximumAmbientCacheSize(bytes);
    }
    return runtime;
  }

  /// Releases [runtime] and forgets it.
  static Future<void> release(RuntimeHandle runtime) async {
    _live.remove(runtime);
    await runtime.release();
  }

  /// The headers the library or the platform manages, which the C API
  /// refuses in a resource transform's answer
  /// (`mln_resource_transform_response`). `User-Agent` is not one of them: it
  /// replaces the library's own, as with the SDKs.
  static const managedHeaders = {
    'accept-encoding',
    'connection',
    'content-length',
    'host',
    'if-modified-since',
    'if-none-match',
    'keep-alive',
    'proxy-authorization',
    'proxy-connection',
    'range',
    'te',
    'trailer',
    'transfer-encoding',
    'upgrade',
  };

  /// Sends [headers] with every request of every runtime, now and later.
  ///
  /// The headers the library manages, such as `Host`, can't be set on this
  /// engine: they are left out with a warning, and the others are sent.
  static Future<void> setHttpHeaders(Map<String, String> headers) async {
    final skipped = headers.keys
        .where((name) => managedHeaders.contains(name.toLowerCase()))
        .toList();
    if (skipped.isNotEmpty) {
      debugPrint(
        'maplibre_gl_native: the C library manages these HTTP headers, so '
        'they are not sent: ${skipped.join(', ')}',
      );
    }
    _headers = Map.unmodifiable({
      for (final MapEntry(:key, :value) in headers.entries)
        if (!managedHeaders.contains(key.toLowerCase())) key: value,
    });
    await Future.wait(_live.map(_applyHeaders));
  }

  static int? _maximumAmbientCacheSize;

  /// Limits the ambient cache of every runtime, now and later. The C
  /// library keeps the limit per runtime, and the maps' runtimes write the
  /// tiles, so the offline manager's runtime alone would not keep the
  /// database within it.
  static Future<void> setMaximumAmbientCacheSize(int bytes) async {
    _maximumAmbientCacheSize = bytes;
    await Future.wait([
      for (final runtime in _live) runtime.setMaximumAmbientCacheSize(bytes),
    ]);
  }

  static Future<void> _applyHeaders(RuntimeHandle runtime) async {
    try {
      await runtime.setResourceTransform(
        transform: _headers.isEmpty ? null : _headerTransform(_headers),
      );
    } on Object catch (error) {
      debugPrint('maplibre_gl_native: setting HTTP headers failed: $error');
    }
  }
}

/// A transform that adds [headers] to every request of every kind, as the
/// Android backend's OkHttp interceptor does.
ResourceTransform _headerTransform(Map<String, String> headers) {
  final response = ResourceTransformResponse(
    headers: [
      for (final MapEntry(:key, :value) in headers.entries)
        HttpHeader(name: key, value: value),
    ],
  );
  return ResourceTransform(
    callback: (kind, url, request) => request.complete(response: response),
  );
}
