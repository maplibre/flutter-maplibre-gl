import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/map_gestures.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart';

/// Records the inputs and answers each with [answer], no next tick unless
/// told otherwise.
final class _FakeSink implements GestureSink {
  final inputs = <GestureInput>[];
  GestureResult Function(GestureInput input, double timeMs) answer = (_, _) =>
      GestureResult();
  var disposed = false;

  Iterable<GestureDelta> get deltas =>
      inputs.whereType<GestureInputDelta>().map((input) => input.value);
  Iterable<GestureDeltaEnd> get ends =>
      inputs.whereType<GestureInputDeltaEnd>().map((input) => input.value);
  int get ticks => inputs.whereType<GestureInputTick>().length;

  @override
  GestureResult handle(GestureInput input, double timeMs) {
    inputs.add(input);
    return answer(input, timeMs);
  }

  @override
  void dispose() => disposed = true;
}

final class _Calls {
  final taps = <Offset>[];
  final longPresses = <Offset>[];
  var starts = 0;
  var ends = 0;
}

void main() {
  late _FakeSink sink;
  late GestureFlags flags;
  late _Calls calls;

  setUp(() {
    sink = _FakeSink();
    flags = GestureFlags();
    calls = _Calls();
  });

  tearDown(() => flags.dispose());

  Widget gestures({GestureFlags? withFlags, FeatureDragHooks? featureDrag}) =>
      MapGestures(
        recognizer: () => sink,
        flags: withFlags ?? flags,
        onTap: calls.taps.add,
        onLongPress: calls.longPresses.add,
        onGestureStart: () => calls.starts++,
        onGestureEnd: () => calls.ends++,
        featureDrag: featureDrag,
        child: const SizedBox.expand(),
      );

  Future<void> pumpGestures(
    WidgetTester tester, {
    FeatureDragHooks? featureDrag,
  }) => tester.pumpWidget(gestures(featureDrag: featureDrag));

  /// Moves [gesture] by [step] [count] times, a frame each.
  Future<void> move(
    WidgetTester tester,
    TestGesture gesture,
    Offset step, {
    int count = 10,
  }) async {
    for (var i = 0; i < count; i++) {
      await gesture.moveBy(step);
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  /// Moves two fingers, one step each, [count] times.
  Future<void> moveBoth(
    WidgetTester tester,
    TestGesture a,
    Offset stepA,
    TestGesture b,
    Offset stepB, {
    int count = 20,
  }) async {
    for (var i = 0; i < count; i++) {
      await a.moveBy(stepA);
      await b.moveBy(stepB);
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  group('one finger', () {
    testWidgets('pans around the finger and flings on release', (
      tester,
    ) async {
      await pumpGestures(tester);
      final finger = await tester.startGesture(const Offset(200, 200));
      await move(tester, finger, const Offset(10, 5));
      await finger.up();
      await tester.pump();

      final deltas = sink.deltas.toList();
      expect(deltas, isNotEmpty);
      for (final delta in deltas) {
        expect(delta.hasAnchor, isTrue);
        expect(delta.zoom, 0);
        expect(delta.bearing, 0);
        expect(delta.pitch, 0);
      }
      final panX = deltas.fold(0.0, (sum, d) => sum + d.pan.x);
      final panY = deltas.fold(0.0, (sum, d) => sum + d.pan.y);
      expect(panY, closeTo(panX / 2, 1e-6));
      expect(panX, greaterThan(0));
      expect(sink.ends.single.hasFling, isTrue);
      expect(calls.starts, 1);
      expect(calls.ends, 1);
    });

    testWidgets('moves nothing with scroll gestures off', (tester) async {
      flags.apply({'scrollGesturesEnabled': false});
      await pumpGestures(tester);
      final finger = await tester.startGesture(const Offset(200, 200));
      await move(tester, finger, const Offset(10, 0));
      await finger.up();
      await tester.pump();

      expect(sink.inputs, isEmpty);
      expect(calls.starts, 0);
    });
  });

  group('two fingers', () {
    testWidgets('a pinch zooms', (tester) async {
      await pumpGestures(tester);
      final a = await tester.startGesture(const Offset(300, 300), pointer: 1);
      final b = await tester.startGesture(const Offset(400, 300), pointer: 2);
      await moveBoth(tester, a, const Offset(-5, 0), b, const Offset(5, 0));
      await a.up();
      await b.up();
      await tester.pump();

      final zoom = sink.deltas.fold(0.0, (sum, d) => sum + d.zoom);
      expect(zoom, greaterThan(0.5));
      expect(sink.deltas.every((d) => d.pitch == 0), isTrue);
      // Two fingers lifting do not fling.
      expect(sink.ends.last.hasFling, isFalse);
    });

    testWidgets('a pinch only pans with zoom gestures off', (tester) async {
      flags.apply({'zoomGesturesEnabled': false});
      await pumpGestures(tester);
      final a = await tester.startGesture(const Offset(300, 300), pointer: 1);
      final b = await tester.startGesture(const Offset(400, 300), pointer: 2);
      await moveBoth(tester, a, const Offset(-5, 0), b, const Offset(5, 5));

      expect(sink.deltas, isNotEmpty);
      expect(sink.deltas.every((d) => d.zoom == 0), isTrue);
      await a.up();
      await b.up();
    });

    testWidgets('a twist turns the camera the other way', (tester) async {
      await pumpGestures(tester);
      final a = await tester.startGesture(const Offset(300, 300), pointer: 1);
      final b = await tester.startGesture(const Offset(400, 300), pointer: 2);
      // Counterclockwise on the screen: the map turns with the fingers, so
      // the camera turns clockwise.
      await moveBoth(tester, a, const Offset(0, 3), b, const Offset(0, -3));
      await a.up();
      await b.up();

      final bearing = sink.deltas.fold(0.0, (sum, d) => sum + d.bearing);
      expect(bearing, greaterThan(10));
    });

    testWidgets('a twist turns nothing with rotate gestures off', (
      tester,
    ) async {
      flags.apply({'rotateGesturesEnabled': false});
      await pumpGestures(tester);
      final a = await tester.startGesture(const Offset(300, 300), pointer: 1);
      final b = await tester.startGesture(const Offset(400, 300), pointer: 2);
      await moveBoth(tester, a, const Offset(0, 3), b, const Offset(0, -3));
      await a.up();
      await b.up();

      expect(sink.deltas, isNotEmpty);
      expect(sink.deltas.every((d) => d.bearing == 0), isTrue);
    });

    testWidgets('a vertical drag side by side tilts', (tester) async {
      await pumpGestures(tester);
      final a = await tester.startGesture(const Offset(300, 400), pointer: 1);
      final b = await tester.startGesture(const Offset(400, 400), pointer: 2);
      await moveBoth(tester, a, const Offset(0, -4), b, const Offset(0, -4));
      await a.up();
      await b.up();

      final deltas = sink.deltas.toList();
      expect(deltas, isNotEmpty);
      // Up tilts the camera toward the horizon, a quarter degree a pixel.
      final pitch = deltas.fold(0.0, (sum, d) => sum + d.pitch);
      expect(pitch, greaterThan(0));
      expect(pitch, lessThanOrEqualTo(80 * 0.25));
      for (final delta in deltas) {
        expect(delta.zoom, 0);
        expect(delta.bearing, 0);
        expect(delta.pan.x, 0);
        expect(delta.pan.y, 0);
      }
    });

    testWidgets('a vertical drag pans with tilt gestures off', (tester) async {
      flags.apply({'tiltGesturesEnabled': false});
      await pumpGestures(tester);
      final a = await tester.startGesture(const Offset(300, 400), pointer: 1);
      final b = await tester.startGesture(const Offset(400, 400), pointer: 2);
      await moveBoth(tester, a, const Offset(0, -4), b, const Offset(0, -4));
      await a.up();
      await b.up();

      expect(sink.deltas.every((d) => d.pitch == 0), isTrue);
      final panY = sink.deltas.fold(0.0, (sum, d) => sum + d.pan.y);
      expect(panY, lessThan(0));
    });
  });

  group('taps', () {
    testWidgets('a double tap zooms in by one at the tap', (tester) async {
      await pumpGestures(tester);
      await tester.tapAt(const Offset(120, 80));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(120, 80));
      await tester.pumpAndSettle();

      final delta = sink.deltas.single;
      expect(delta.discrete, isTrue);
      expect(delta.zoom, 1);
      expect(delta.hasAnchor, isTrue);
      expect(delta.anchor.x, 120);
      expect(delta.anchor.y, 80);
      expect(calls.taps, isEmpty);
    });

    testWidgets('a tap waits for a double tap only while one zooms', (
      tester,
    ) async {
      await pumpGestures(tester);
      await tester.tapAt(const Offset(10, 20));
      await tester.pump();
      expect(calls.taps, isEmpty);
      await tester.pump(kDoubleTapTimeout);
      expect(calls.taps, [const Offset(10, 20)]);

      flags.apply({'doubleClickZoomEnabled': false});
      await tester.pump();
      await tester.tapAt(const Offset(30, 40));
      await tester.pump();
      expect(calls.taps, [const Offset(10, 20), const Offset(30, 40)]);
      expect(sink.inputs, isEmpty);
    });

    testWidgets('new flags apply to the next tap', (tester) async {
      await pumpGestures(tester);
      final off = GestureFlags()..apply({'zoomGesturesEnabled': false});
      addTearDown(off.dispose);
      await tester.pumpWidget(gestures(withFlags: off));

      await tester.tapAt(const Offset(30, 40));
      await tester.pump();
      expect(calls.taps, [const Offset(30, 40)]);
    });

    testWidgets('a long press is reported where it is', (tester) async {
      await pumpGestures(tester);
      await tester.longPressAt(const Offset(50, 60));
      await tester.pumpAndSettle();
      expect(calls.longPresses, [const Offset(50, 60)]);
      expect(sink.inputs, isEmpty);
    });
  });

  group('the glide', () {
    testWidgets('ticks on each frame until it ends', (tester) async {
      var frames = 3;
      sink.answer = (input, _) => GestureResult(
        nextTick:
            input is GestureInputDeltaEnd ||
                (input is GestureInputTick && --frames > 0)
            ? GestureNextTick.frame
            : GestureNextTick.none,
      );
      await pumpGestures(tester);
      final finger = await tester.startGesture(const Offset(200, 200));
      await move(tester, finger, const Offset(10, 0));
      await finger.up();
      expect(calls.ends, 0);

      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(sink.ticks, 3);
      expect(calls.ends, 1);
    });

    testWidgets('ticks at the time it asks for', (tester) async {
      var waited = false;
      sink.answer = (input, timeMs) => switch (input) {
        GestureInputDeltaEnd() => GestureResult(
          nextTick: GestureNextTick.at,
          nextTickMs: timeMs + 200,
        ),
        GestureInputTick() when !waited => () {
          waited = true;
          return GestureResult();
        }(),
        _ => GestureResult(),
      };
      await pumpGestures(tester);
      final finger = await tester.startGesture(const Offset(200, 200));
      await move(tester, finger, const Offset(10, 0));
      await finger.up();
      await tester.pump(const Duration(milliseconds: 100));
      expect(sink.ticks, 0);
      expect(calls.ends, 0);

      await tester.pump(const Duration(milliseconds: 150));
      expect(sink.ticks, 1);
      expect(calls.ends, 1);
    });

    testWidgets('stops when the map goes away', (tester) async {
      sink.answer = (_, timeMs) => GestureResult(
        nextTick: GestureNextTick.at,
        nextTickMs: timeMs + 200,
      );
      await pumpGestures(tester);
      final finger = await tester.startGesture(const Offset(200, 200));
      await move(tester, finger, const Offset(10, 0));
      await finger.up();
      await tester.pumpWidget(const SizedBox());
      final ticks = sink.ticks;
      await tester.pump(const Duration(seconds: 1));

      expect(sink.disposed, isTrue);
      expect(sink.ticks, ticks);
    });
  });

  group('feature drag', () {
    late List<Offset> started;
    late List<Offset> updated;
    late List<Offset> ended;
    late Completer<bool> grab;

    setUp(() {
      started = [];
      updated = [];
      ended = [];
    });

    /// The hooks, with a lookup the test answers through [grab]. The
    /// completer is made here, in the test's fake time, so its answer
    /// arrives on the next pump.
    FeatureDragHooks hooks({bool enabled = true}) {
      grab = Completer<bool>();
      return FeatureDragHooks(
        enabled: () => enabled,
        start: (point) {
          started.add(point);
          return grab.future;
        },
        update: updated.add,
        end: ended.add,
      );
    }

    testWidgets('a grabbed feature follows the finger, the map stays', (
      tester,
    ) async {
      await pumpGestures(tester, featureDrag: hooks());
      final finger = await tester.startGesture(const Offset(200, 200));
      await move(tester, finger, const Offset(10, 0), count: 5);
      // The drag grabs what was under the finger when it went down.
      expect(started, [const Offset(200, 200)]);

      grab.complete(true);
      await tester.pump();
      // The finger moved while the hooks looked: the feature catches up.
      expect(updated.last.dx, greaterThan(200));
      await move(tester, finger, const Offset(10, 0), count: 3);
      await finger.up();
      await tester.pump();

      expect(updated.last, ended.single);
      expect(sink.inputs, isEmpty);
      expect(calls.starts, 0);
    });

    testWidgets('a miss lets the map pan once the lookup answers', (
      tester,
    ) async {
      await pumpGestures(tester, featureDrag: hooks());
      final finger = await tester.startGesture(const Offset(200, 200));
      await move(tester, finger, const Offset(10, 0), count: 5);
      expect(sink.inputs, isEmpty);

      grab.complete(false);
      await tester.pump();
      await move(tester, finger, const Offset(10, 0), count: 3);
      await finger.up();
      await tester.pump();

      expect(sink.deltas, isNotEmpty);
      expect(updated, isEmpty);
      expect(ended, isEmpty);
    });

    testWidgets('a feature lifted before the lookup answers still drops', (
      tester,
    ) async {
      await pumpGestures(tester, featureDrag: hooks());
      final finger = await tester.startGesture(const Offset(200, 200));
      await move(tester, finger, const Offset(10, 0), count: 5);
      await finger.up();
      await tester.pump();

      grab.complete(true);
      await tester.pump();
      expect(updated, hasLength(1));
      expect(ended, [updated.single]);
    });

    testWidgets('a second finger ends the drag where it is', (tester) async {
      await pumpGestures(tester, featureDrag: hooks());
      final a = await tester.startGesture(const Offset(200, 200), pointer: 1);
      await move(tester, a, const Offset(10, 0), count: 5);
      grab.complete(true);
      await tester.pump();

      final grabbedUpdates = updated.length;
      final b = await tester.startGesture(const Offset(400, 200), pointer: 2);
      await moveBoth(tester, a, const Offset(-5, 0), b, const Offset(5, 0));
      expect(ended, hasLength(1));
      // The feature stays where it was dropped, and the fingers pinch.
      expect(updated, hasLength(grabbedUpdates));
      expect(sink.deltas.fold(0.0, (sum, d) => sum + d.zoom), greaterThan(0));
      await a.up();
      await b.up();
      await tester.pump();
      expect(ended, hasLength(1));
    });

    testWidgets('a second finger before the lookup answers drops it', (
      tester,
    ) async {
      await pumpGestures(tester, featureDrag: hooks());
      final a = await tester.startGesture(const Offset(200, 200), pointer: 1);
      await move(tester, a, const Offset(10, 0), count: 5);
      final b = await tester.startGesture(const Offset(400, 200), pointer: 2);
      await moveBoth(tester, a, const Offset(-5, 0), b, const Offset(5, 0));

      grab.complete(true);
      await tester.pump();
      await a.up();
      await b.up();
      await tester.pump();
      expect(updated, isEmpty);
      expect(ended, isEmpty);
      // The fingers pinched the map instead.
      expect(sink.deltas.fold(0.0, (sum, d) => sum + d.zoom), greaterThan(0));
    });

    testWidgets('dragging off leaves the map to pan', (tester) async {
      await pumpGestures(tester, featureDrag: hooks(enabled: false));
      final finger = await tester.startGesture(const Offset(200, 200));
      await move(tester, finger, const Offset(10, 0));
      await finger.up();
      await tester.pump();

      expect(started, isEmpty);
      expect(sink.deltas, isNotEmpty);
    });
  });
}
