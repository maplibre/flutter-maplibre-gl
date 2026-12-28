// Uses real JS promises, so it needs a browser:
// `flutter test --platform chrome`.
@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_web/src/interop/style/sources/geojson_source_interop.dart';
import 'package:maplibre_gl_web/src/pending_source_data.dart';
import 'package:maplibre_gl_web/src/style/sources/geojson_source.dart';

void main() {
  late PendingSourceData pending;
  late Completer<JSAny?> worker;
  late GeoJsonSource source;

  setUp(() {
    pending = PendingSourceData();
    worker = Completer<JSAny?>();
    final target = JSObject()
      ..setProperty('setData'.toJS, ((JSAny _) => worker.future.toJS).toJS);
    source = GeoJsonSource.fromJsObject(target as GeoJsonSourceJsImpl);
  });

  test('a change completes once the worker answers, not before', () async {
    var completed = false;
    final change = pending
        .set(source, JSObject())
        .then((_) => completed = true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(completed, isFalse);

    worker.complete(null);
    await change;
    expect(completed, isTrue);
  });

  test('a change fails with the error of the library', () async {
    final change = pending.set(source, JSObject());
    worker.completeError(StateError('invalid data'));
    await expectLater(change, throwsA(anything));
  });

  test('completeAll completes a change the worker never answers', () async {
    final changes = [
      pending.set(source, JSObject()),
      pending.set(source, JSObject()),
    ];
    pending.completeAll();
    await Future.wait(changes);
  });

  test('an answer after completeAll does nothing', () async {
    final change = pending.set(source, JSObject());
    pending.completeAll();
    worker.completeError(StateError('late'));
    await change;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  });
}
