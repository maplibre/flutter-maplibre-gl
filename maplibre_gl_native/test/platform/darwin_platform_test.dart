import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/platform/frame_target.dart';
import 'package:maplibre_gl_native/src/platform/native_platform.dart';

void main() {
  test('the engine runs on Android, iOS, macOS, Windows and Linux', () {
    expect(NativePlatform.supports(TargetPlatform.android), isTrue);
    expect(NativePlatform.supports(TargetPlatform.iOS), isTrue);
    expect(NativePlatform.supports(TargetPlatform.macOS), isTrue);
    expect(NativePlatform.supports(TargetPlatform.windows), isTrue);
    expect(NativePlatform.supports(TargetPlatform.linux), isTrue);
    expect(NativePlatform.supports(TargetPlatform.fuchsia), isFalse);
  });

  group('HeldFrames', () {
    late List<String> released;
    late HeldFrames<String> held;

    setUp(() {
      released = [];
      held = HeldFrames(released.add);
    });

    test('keeps the frame on screen, even when its slot is free', () {
      held
        ..add(0, 'a')
        ..releaseFree((_) => false);
      expect(released, isEmpty);
      expect(held.length, 1);
    });

    test('releases replaced frames whose slots Flutter left', () {
      held
        ..add(0, 'a')
        ..add(1, 'b')
        ..add(2, 'c')
        ..releaseFree((slot) => slot == 1);
      expect(released, ['a']);
      expect(held.length, 2);

      held.releaseFree((_) => false);
      expect(released, ['a', 'b']);
      expect(held.length, 1);
    });

    test('releaseAll gives every frame back, oldest first', () {
      held
        ..add(0, 'a')
        ..add(1, 'b')
        ..releaseAll();
      expect(released, ['a', 'b']);
      expect(held.length, 0);
    });
  });
}
