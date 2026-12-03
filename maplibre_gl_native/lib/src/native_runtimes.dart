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
    return runtime;
  }

  /// Releases [runtime] and forgets it.
  static Future<void> release(RuntimeHandle runtime) async {
    _live.remove(runtime);
    await runtime.release();
  }

  /// Sends [headers] with every request of every runtime, now and later.
  static Future<void> setHttpHeaders(Map<String, String> headers) async {
    _headers = Map.unmodifiable(headers);
    await Future.wait(_live.map(_applyHeaders));
  }

  static Future<void> _applyHeaders(RuntimeHandle runtime) async {
    try {
      if (_headers.isEmpty) {
        await runtime.clearHttpHeaderTransform();
      } else {
        await runtime.setHttpHeaderTransform(_headerTransform(_headers));
      }
    } on Object catch (error) {
      debugPrint('maplibre_gl_native: setting HTTP headers failed: $error');
    }
  }
}

/// One rule that adds [headers] to every request of every kind, as the
/// Android backend's OkHttp interceptor does.
HttpHeaderTransform _headerTransform(Map<String, String> headers) =>
    HttpHeaderTransform(
      rules: [
        HttpHeaderRule(
          flags: UrlMatchFlag.glob,
          url: '**',
          headers: [
            for (final MapEntry(:key, :value) in headers.entries)
              HttpHeader(name: key, value: value),
          ],
        ),
      ],
    );
