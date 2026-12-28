import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/features/image_codec.dart';
import 'package:maplibre_gl_native/src/features/snapshot.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

void main() {
  test('snapshotSize takes the view size for a side left out', () {
    const view = mln.LogicalExtent(width: 400, height: 300, scaleFactor: 2);
    expect(snapshotSize(null, null, view), (width: 400, height: 300));
    expect(snapshotSize(100, null, view), (width: 100, height: 300));
    expect(snapshotSize(100, 50, view), (width: 100, height: 50));
  });

  group('SnapshotCalls', () {
    test('answers the current call', () async {
      final calls = SnapshotCalls();
      final bytes = Uint8List.fromList([1, 2]);
      expect(await calls.run((_) async => bytes), bytes);
    });

    test('a newer call fails the one still running', () async {
      final calls = SnapshotCalls();
      final first = Completer<Uint8List>();
      late bool Function() firstIsCurrent;
      final older = calls.run((isCurrent) {
        firstIsCurrent = isCurrent;
        return first.future;
      });
      final newer = calls.run((_) async => Uint8List(1));
      await expectLater(
        older,
        throwsA(
          isA<PlatformException>()
              .having((e) => e.code, 'code', 'SNAPSHOT_ERROR')
              .having(
                (e) => e.message,
                'message',
                'A newer takeSnapshot call cancelled this one.',
              ),
        ),
      );
      expect(firstIsCurrent(), isFalse);
      first.complete(Uint8List(2));
      expect(await newer, hasLength(1));
    });

    test('cancel fails the running call with its code', () async {
      final calls = SnapshotCalls();
      final pending = calls.run((_) => Completer<Uint8List>().future);
      calls.cancel('MAP_DISPOSED', 'gone');
      await expectLater(
        pending,
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'MAP_DISPOSED',
          ),
        ),
      );
    });

    test('an error of the current call reaches its caller', () async {
      final calls = SnapshotCalls();
      await expectLater(
        calls.run((_) async => throw PlatformException(code: 'SNAPSHOT_ERROR')),
        throwsA(isA<PlatformException>()),
      );
    });
  });

  group('image codec', () {
    test('a PNG of premultiplied pixels decodes back to them', () async {
      // 2 by 1: opaque red, and green at half opacity (premultiplied).
      final pixels = Uint8List.fromList([255, 0, 0, 255, 0, 128, 0, 128]);
      final png = await encodePng(pixels, width: 2, height: 1, stride: 8);
      expect(png.sublist(1, 4), 'PNG'.codeUnits);

      final image = (await decodeImage(png))!;
      expect(image.width, 2);
      expect(image.height, 1);
      expect(image.stride, 8);
      expect(image.pixels.sublist(0, 4), [255, 0, 0, 255]);
      expect(image.pixels[7], 128);
      expect(image.pixels[5], closeTo(128, 1));
    });

    test('encodePng honors a row stride wider than the row', () async {
      final pixels = Uint8List.fromList([
        ...[0, 0, 255, 255, 9, 9, 9, 9],
        ...[255, 255, 255, 255, 9, 9, 9, 9],
      ]);
      final png = await encodePng(pixels, width: 1, height: 2, stride: 8);
      final image = (await decodeImage(png))!;
      expect(image.pixels, [0, 0, 255, 255, 255, 255, 255, 255]);
    });

    test('decodeImage is null for bytes that are no image', () async {
      expect(await decodeImage(Uint8List.fromList([1, 2, 3])), isNull);
    });
  });
}
