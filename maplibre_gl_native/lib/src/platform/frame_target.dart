// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// HeldFrames is adapted from flutter-maplibre (RingTarget in
// packages/maplibre_native/lib/src/frame_target.dart), under the BSD 3-Clause
// License: https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE

import 'package:flutter/foundation.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart';

/// Ring depth: one slot Flutter shows, one MapLibre renders into, and one
/// spare for the frame Flutter may still read on the GPU.
const ringSlotCount = 3;

/// How the frames of one map reach Flutter: the Flutter texture, the render
/// target the session draws into, and what each platform does with a frame.
///
/// The renderer calls [attach], [resize], [present], [beforeRelease] and
/// [dispose] one at a time, in order.
abstract base class FrameTarget {
  /// The Flutter texture id, for a `Texture` widget. May change after
  /// [restoreTexture].
  int get textureId;

  /// Whether the target takes frames now.
  bool get acceptsFrames => true;

  /// Attaches a render session of [map] at [extent], with [options], which
  /// carry the session's frame wake.
  RenderSessionHandle attach(
    MapHandle map,
    LogicalExtent extent,
    RenderSessionAttachOptions options,
  );

  /// Sizes the texture and [session] to [extent].
  Future<void> resize(RenderSessionHandle session, LogicalExtent extent);

  /// Hands the frame [session] rendered last to Flutter, before the next
  /// frame is demanded. Answers false when there was nothing to hand over.
  /// A target whose session presents by itself, as Android's window target,
  /// has nothing to do.
  Future<bool> present(RenderSessionHandle session) async => true;

  /// Gives back what the target holds of [session] (acquired frames), right
  /// before the session is released.
  Future<void> beforeRelease(RenderSessionHandle session) async {}

  /// Gives up the texture while the map sleeps, where the platform keeps
  /// memory for it, and gets a new one on wake.
  void releaseTexture() {}
  void restoreTexture() {}

  /// Releases the texture once the session, map and runtime are closed.
  void dispose();
}

/// The frames a ring target holds acquired, oldest first: the last one is
/// on screen, and the others wait until Flutter stops sampling their slots.
@visibleForTesting
final class HeldFrames<F> {
  HeldFrames(this._release);

  final void Function(F frame) _release;
  final _held = <(int, F)>[];

  int get length => _held.length;

  /// Holds [frame] of [slot] as the one on screen.
  void add(int slot, F frame) => _held.add((slot, frame));

  /// Releases the replaced frames whose slots [inUse] reports free. The
  /// frame on screen stays.
  void releaseFree(bool Function(int slot) inUse) {
    if (_held.length < 2) return;
    final onScreen = _held.removeLast();
    _held.removeWhere((held) {
      final (slot, frame) = held;
      if (inUse(slot)) return false;
      _release(frame);
      return true;
    });
    _held.add(onScreen);
  }

  /// Releases every frame.
  void releaseAll() {
    final frames = [..._held];
    _held.clear();
    for (final (_, frame) in frames) {
      _release(frame);
    }
  }
}
