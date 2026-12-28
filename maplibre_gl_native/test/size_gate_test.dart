import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/size_gate.dart';

/// Lets the microtasks and timers queued so far run.
Future<void> settle() => Future<void>.delayed(Duration.zero);

Matcher mapDisposed() => isA<PlatformException>().having(
  (e) => e.code,
  'code',
  'MAP_DISPOSED',
);

void main() {
  test('a call runs at once while the view has a size', () async {
    final gate = SizeGate()..hasSize = true;
    expect(await gate.run(() async => 1), 1);
  });

  test('a call that moves the camera waits for a size', () async {
    final gate = SizeGate();
    var ran = false;
    final call = gate.run(() async => ran = true);
    await settle();
    expect(ran, isFalse);
    gate.hasSize = true;
    expect(await call, isTrue);
  });

  test('the waiting calls run in order, each after the one before', () async {
    final gate = SizeGate();
    final log = <String>[];
    final first = Completer<void>();
    final a = gate.run(() async {
      log.add('a start');
      await first.future;
      log.add('a end');
    });
    final b = gate.run(() async => log.add('b'));
    final c = gate.run(() async => log.add('c'), readsCamera: true);
    gate.hasSize = true;
    await settle();
    expect(log, ['a start']);
    first.complete();
    await Future.wait([a, b, c]);
    expect(log, ['a start', 'a end', 'b', 'c']);
  });

  test('a call made while others wait goes after them', () async {
    final gate = SizeGate();
    final log = <String>[];
    final first = Completer<void>();
    final a = gate.run(() async {
      await first.future;
      log.add('a');
    });
    final b = gate.run(() async => log.add('b'));
    gate.hasSize = true;
    // The view has a size, but b still waits behind a.
    final d = gate.run(() async => log.add('d'));
    await settle();
    expect(log, isEmpty);
    first.complete();
    await Future.wait([a, b, d]);
    expect(log, ['a', 'b', 'd']);
  });

  test('a call that reads the camera waits only for the first size', () async {
    final gate = SizeGate();
    var read = false;
    final call = gate.run(() async => read = true, readsCamera: true);
    await settle();
    expect(read, isFalse);
    gate.hasSize = true;
    expect(await call, isTrue);

    gate.hasSize = false;
    expect(await gate.run(() async => 2, readsCamera: true), 2);
  });

  test(
    'the calls that move the camera wait again once the size is gone',
    () async {
      final gate = SizeGate()..hasSize = true;
      gate.hasSize = false;
      var ran = false;
      final call = gate.run(() async => ran = true);
      await settle();
      expect(ran, isFalse);
      gate.hasSize = true;
      expect(await call, isTrue);
    },
  );

  test('an error of a waiting call reaches its caller only', () async {
    final gate = SizeGate();
    final failing = gate.run<void>(() async => throw StateError('no'));
    final next = gate.run(() async => 3);
    gate.hasSize = true;
    await expectLater(failing, throwsStateError);
    expect(await next, 3);
  });

  test('close fails the waiting calls with MAP_DISPOSED', () async {
    final gate = SizeGate();
    var ran = false;
    final move = gate.run(() async => ran = true);
    final snapshot = gate.run(() async => ran = true, readsCamera: true);
    gate.close();
    await expectLater(move, throwsA(mapDisposed()));
    await expectLater(snapshot, throwsA(mapDisposed()));
    gate.hasSize = true;
    await settle();
    expect(ran, isFalse);
  });

  test('a call after close fails with MAP_DISPOSED', () async {
    final gate = SizeGate()
      ..hasSize = true
      ..close();
    await expectLater(gate.run(() async => 1), throwsA(mapDisposed()));
  });
}
