import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:maplibre_gl_native/src/platform/native_platform.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart';

/// What every runtime of the process shares: the database file, the HTTP
/// headers, and the list of live runtimes that header changes apply to.
///
/// The headers of `setHttpHeaders` go with every request. Those of the
/// controller's `setCustomHeaders` go with the requests whose URL matches
/// their filter, and replace a global header of the same name.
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
  static Map<String, String> _customHeaders = const {};

  /// The filter of [_customHeaders]. A pattern that doesn't compile is null
  /// and matches nothing, as on Android.
  static List<RegExp?> _customFilter = const [];

  /// Creates a runtime on the shared database, with the current headers.
  static Future<RuntimeHandle> create() async {
    NativePlatform.current.initialize();
    final runtime = RuntimeHandle.create(
      options: RuntimeOptions(cachePath: databasePath),
    );
    _live.add(runtime);
    if (_hasHeaders) await _applyHeaders(runtime);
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
    _warnManaged(headers.keys);
    _headers = Map.unmodifiable(headers);
    await Future.wait(_live.map(_applyHeaders));
  }

  /// The headers of the last [setCustomHeaders], as they were given.
  static Map<String, String> get customHeaders => _customHeaders;

  /// Sends [headers] with the requests whose URL matches a pattern of
  /// [filter], or with every request when [filter] is empty, as the SDKs do.
  /// A pattern matches anywhere in the URL. A header with a blank value
  /// removes the global one of the same name from those requests.
  static Future<void> setCustomHeaders(
    Map<String, String> headers,
    List<String> filter,
  ) async {
    _warnManaged(headers.keys);
    _customHeaders = Map.unmodifiable(headers);
    _customFilter = List.unmodifiable(filter.map(_compile));
    await Future.wait(_live.map(_applyHeaders));
  }

  /// The headers a request to [url] carries: the global ones, then the
  /// custom ones if the filter matches [url]. Blank names, blank values and
  /// the headers the library manages are left out.
  @visibleForTesting
  static List<HttpHeader> headersFor(String url) {
    // Lower-case name to the header, since names ignore letter case.
    final merged = <String, HttpHeader>{};
    void put(Map<String, String> headers) {
      for (final MapEntry(key: name, :value) in headers.entries) {
        final key = name.trim().toLowerCase();
        if (key.isEmpty || managedHeaders.contains(key)) continue;
        if (value.trim().isEmpty) {
          merged.remove(key);
        } else {
          merged[key] = HttpHeader(name: name, value: value);
        }
      }
    }

    put(_headers);
    if (_customHeaders.isNotEmpty && _matchesFilter(url)) put(_customHeaders);
    return merged.values.toList();
  }

  /// Clears every header, for tests.
  @visibleForTesting
  static void resetHeaders() {
    _headers = const {};
    _customHeaders = const {};
    _customFilter = const [];
  }

  static bool get _hasHeaders =>
      _headers.isNotEmpty || _customHeaders.isNotEmpty;

  static bool _matchesFilter(String url) =>
      _customFilter.isEmpty ||
      _customFilter.any((pattern) => pattern?.hasMatch(url) ?? false);

  static RegExp? _compile(String pattern) {
    try {
      return RegExp(pattern);
    } on FormatException catch (error) {
      debugPrint(
        'maplibre_gl_native: the header filter $pattern is not a valid '
        'pattern: ${error.message}',
      );
      return null;
    }
  }

  static void _warnManaged(Iterable<String> names) {
    final skipped = names
        .where((name) => managedHeaders.contains(name.trim().toLowerCase()))
        .toList();
    if (skipped.isNotEmpty) {
      debugPrint(
        'maplibre_gl_native: the C library manages these HTTP headers, so '
        'they are not sent: ${skipped.join(', ')}',
      );
    }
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
        transform: _hasHeaders ? _headerTransform : null,
      );
    } on Object catch (error) {
      debugPrint('maplibre_gl_native: setting HTTP headers failed: $error');
    }
  }
}

/// Adds the headers to every request of every kind, as the Android
/// backend's OkHttp interceptor does. It reads the current headers on each
/// request, so a change reaches the requests made after it.
final _headerTransform = ResourceTransform(
  callback: (kind, url, request) => request.complete(
    response: ResourceTransformResponse(
      headers: NativeRuntimes.headersFor(url),
    ),
  ),
);
