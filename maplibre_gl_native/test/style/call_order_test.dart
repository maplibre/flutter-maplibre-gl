import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/style/call_order.dart';

void main() {
  test('calls on the same key run one after the other', () async {
    final order = CallOrder();
    final log = <String>[];
    final first = Completer<void>();
    final a = order.run(['k'], () async {
      log.add('a start');
      await first.future;
      log.add('a end');
    });
    final b = order.run(['k'], () async => log.add('b'));
    await Future<void>.delayed(Duration.zero);
    expect(log, ['a start']);
    first.complete();
    await Future.wait([a, b]);
    expect(log, ['a start', 'a end', 'b']);
  });

  test('a call on another key does not wait', () async {
    final order = CallOrder();
    final log = <String>[];
    final first = Completer<void>();
    final a = order.run(['x'], () async {
      await first.future;
      log.add('a');
    });
    await order.run(['y'], () async => log.add('b'));
    expect(log, ['b']);
    first.complete();
    await a;
  });

  test('a call with several keys waits for each', () async {
    final order = CallOrder();
    final log = <String>[];
    final x = Completer<void>();
    final y = Completer<void>();
    final a = order.run(['x'], () async {
      await x.future;
      log.add('x');
    });
    final b = order.run(['y'], () async {
      await y.future;
      log.add('y');
    });
    final c = order.run(['x', 'y'], () async => log.add('both'));
    x.complete();
    await a;
    expect(log, ['x']);
    y.complete();
    await Future.wait([b, c]);
    expect(log, ['x', 'y', 'both']);
  });

  test('a failed call does not block the next one', () async {
    final order = CallOrder();
    final failed = order.run<void>(['k'], () async => throw StateError('no'));
    final next = order.run(['k'], () async => 1);
    await expectLater(failed, throwsStateError);
    expect(await next, 1);
  });

  test('layerAdd keys the source, the layer and the one below', () {
    expect(CallOrder.layerAdd('s', 'l', 'b'), [
      'source s',
      'layer l',
      'layer b',
    ]);
    expect(CallOrder.layerAdd(null, 'l', null), ['layer l']);
  });
}
