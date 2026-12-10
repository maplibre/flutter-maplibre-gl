import 'dart:async';
import 'dart:collection';

import 'package:maplibre_gl_native/src/style/style_errors.dart';

/// Holds back the calls that need the map view to have a size, as the iOS
/// SDK does, so a map laid out at 0x0 is still created and answers every
/// other call at once.
///
/// A call that moves the camera waits while the view has no size. A call
/// that reads the camera or draws with it, as `takeSnapshot` does, waits
/// only until the view first has a size. The waiting calls run in the order
/// they came, each once the one before it returned. A call still waiting
/// when the map goes away fails with `MAP_DISPOSED`.
final class SizeGate {
  final _waiting = Queue<_WaitingCall>();
  var _hasSize = false;
  var _hadSize = false;
  var _running = false;
  var _closed = false;

  /// Whether the view has a size now.
  bool get hasSize => _hasSize;

  /// Sets whether the view has a size, and runs the waiting calls once it
  /// has one.
  set hasSize(bool value) {
    if (_closed) return;
    _hasSize = value;
    if (!value) return;
    _hadSize = true;
    unawaited(_runWaiting());
  }

  /// Runs [call] once the view has a size, or once it first had one when
  /// the call only [readsCamera].
  Future<T> run<T>(Future<T> Function() call, {bool readsCamera = false}) {
    if (_closed) return Future.error(StyleErrors.mapDisposed());
    final ready = readsCamera ? _hadSize : _hasSize && _waiting.isEmpty;
    if (ready) return Future.sync(call);
    final answer = Completer<T>();
    _waiting.add(
      _WaitingCall(
        readsCamera: readsCamera,
        run: () async {
          try {
            answer.complete(await call());
          } on Object catch (error, stack) {
            answer.completeError(error, stack);
          }
        },
        fail: answer.completeError,
      ),
    );
    return answer.future;
  }

  Future<void> _runWaiting() async {
    if (_running) return;
    _running = true;
    try {
      while (!_closed && _waiting.isNotEmpty) {
        final next = _waiting.first;
        // The view lost its size again: the calls that move the camera wait
        // for the next one.
        if (!_hasSize && !(next.readsCamera && _hadSize)) return;
        _waiting.removeFirst();
        await next.run();
      }
    } finally {
      _running = false;
    }
  }

  /// Fails the waiting calls, and every later one, with `MAP_DISPOSED`.
  void close() {
    _closed = true;
    while (_waiting.isNotEmpty) {
      _waiting.removeFirst().fail(StyleErrors.mapDisposed());
    }
  }
}

final class _WaitingCall {
  _WaitingCall({
    required this.readsCamera,
    required this.run,
    required this.fail,
  });

  final bool readsCamera;
  final Future<void> Function() run;
  final void Function(Object error) fail;
}
