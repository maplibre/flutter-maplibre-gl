import 'dart:async';

/// Keeps the calls that name the same source or layer in call order.
///
/// Every style call awaits the map, and most ask it a question before they
/// change it. Two calls made in the same turn would otherwise interleave: a
/// layer added right after its source could look for the source before the
/// source is added. Each call here runs after the calls still in flight on
/// any of its keys, and a call on other keys does not wait.
class CallOrder {
  final Map<String, Future<Object?>> _pending = {};

  /// The key of the source [sourceId].
  static String source(String sourceId) => 'source $sourceId';

  /// The key of the layer [layerId].
  static String layer(String layerId) => 'layer $layerId';

  /// The keys of a layer add: its source, the layer, and the layer it goes
  /// below.
  static List<String> layerAdd(
    String? sourceId,
    String layerId,
    String? belowLayerId,
  ) => [
    if (sourceId != null) source(sourceId),
    layer(layerId),
    if (belowLayerId != null) layer(belowLayerId),
  ];

  /// Runs [call] after the calls in flight on [keys], and counts it as in
  /// flight on them until it completes.
  Future<T> run<T>(Iterable<String> keys, Future<T> Function() call) {
    final names = keys.toSet();
    final before = {for (final name in names) ?_pending[name]};
    // A failed call must not block the calls behind it: its error is ignored
    // for the chaining only, and its caller still sees it.
    final next = before.isEmpty
        ? Future.sync(call)
        : Future.wait(
            before.map((future) => future.then<void>((_) {}, onError: (_) {})),
          ).then((_) => call());
    for (final name in names) {
      _pending[name] = next;
    }
    unawaited(
      next.then<void>((_) {}, onError: (_) {}).whenComplete(() {
        for (final name in names) {
          if (identical(_pending[name], next)) {
            // Handled just above, so ignoring it here drops no error.
            _pending.remove(name)?.ignore();
          }
        }
      }),
    );
    return next;
  }
}
