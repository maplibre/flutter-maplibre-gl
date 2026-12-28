import 'dart:async';
import 'dart:js_interop';

import 'package:maplibre_gl_web/src/style/sources/geojson_source.dart';

/// The data changes of GeoJSON sources that the maplibre-gl-js workers have
/// not answered yet.
///
/// When maplibre-gl-js drops a style, it stops listening to its workers, and
/// the promise of a change they still work on never settles. [completeAll]
/// completes those changes instead: their source is gone.
class PendingSourceData {
  final _changes = <Completer<void>>{};

  /// Sets the data of [source] to [data]. Completes once the worker has it, or
  /// at the next [completeAll].
  Future<void> set(GeoJsonSource source, JSAny data) {
    final change = Completer<void>();
    _changes.add(change);
    unawaited(
      source
          .setData(data)
          .then(
            (_) {
              if (_changes.remove(change)) change.complete();
            },
            onError: (Object error, StackTrace stack) {
              if (_changes.remove(change)) change.completeError(error, stack);
            },
          ),
    );
    return change.future;
  }

  /// Completes every pending change. Call it once the style is dropped.
  void completeAll() {
    for (final change in _changes) {
      change.complete();
    }
    _changes.clear();
  }
}
