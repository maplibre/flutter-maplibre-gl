// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// The ring target is adapted from flutter-maplibre (RingTarget and
// LibraryRingTarget in packages/maplibre_native/lib/src/frame_target.dart),
// under the BSD 3-Clause License:
// https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:maplibre_gl_native/src/darwin/darwin_plugin.dart';
import 'package:maplibre_gl_native/src/platform/frame_target.dart';
import 'package:maplibre_gl_native/src/platform/native_platform.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart';

/// Ring depth: one slot Flutter shows, one MapLibre renders into, and one
/// spare for the frame Flutter may still read on the GPU.
const ringSlotCount = 3;

/// How often the target checks whether Flutter let go of a replaced frame,
/// while every slot is held and MapLibre waits for one.
const _recycleInterval = Duration(milliseconds: 4);

final class DarwinPlatform implements NativePlatform {
  /// The C library needs no setup on iOS and macOS.
  @override
  void initialize() {}

  /// `<Application Support>/<bundle id>/.mapbox/cache.db`, the file of
  /// `MLNOfflineStorage` in MapLibre iOS. macOS keeps the same layout, inside
  /// the app's container when it is sandboxed.
  @override
  late final String databasePath = DarwinPlugin.databasePath();

  /// Null: a session attached without a device renders through Metal on a
  /// device of its own, also an offscreen snapshot.
  @override
  GpuDeviceHandle? get device => null;

  @override
  FrameTarget createTarget(LogicalExtent extent) => _IoSurfaceRingTarget();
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

/// Renders on the session's core worker through Metal into a ring of
/// [ringSlotCount] BGRA8 IOSurfaces that the C library allocates and exports.
/// Flutter samples the surface of the frame on screen directly, without a
/// copy, so that frame stays acquired, and a frame it replaced is released
/// once Flutter no longer samples its slot.
final class _IoSurfaceRingTarget extends FrameTarget {
  _IoSurfaceRingTarget() : _textureId = DarwinPlugin.createTexture();

  /// The registered texture, which changes when the map wakes.
  int _textureId;

  /// Whether [_textureId] is registered with Flutter.
  var _registered = true;

  /// The number of the session's current ring, so the plugin knows when the
  /// surfaces of a slot change: each attach and each resize makes a new one.
  var _ring = 0;

  final _held = HeldFrames<AcquiredFrameHandle>(
    // The frame's GPU writes completed before it was acquired, and Flutter
    // reads it no more.
    (frame) => frame.release(const GpuSync()),
  );

  Timer? _recycler;

  @override
  int get textureId => _textureId;

  @override
  RenderSessionHandle attach(
    MapHandle map,
    LogicalExtent extent,
    RenderSessionAttachOptions options,
  ) {
    _ring++;
    return map.attach(
      RenderTarget.exportedRing(
        ExportedRingTarget(
          logicalSize: logicalSize(extent),
          textureCount: ringSlotCount,
          exportKinds: GpuExportKindFlag.ioSurface,
        ),
      ),
      // Each frame finishes on the GPU before it can be acquired, since
      // Flutter's copyPixelBuffer waits on no GPU sync.
      options.copyWith(producerSyncKinds: GpuSyncKindFlag.cpuComplete),
      device: NativePlatform.current.device,
    );
  }

  /// The session resizes only while it holds no frame, so the held frames go
  /// first. Flutter keeps showing the old ring's surface, which its pixel
  /// buffer retains, until a frame of the new ring arrives.
  @override
  Future<void> resize(RenderSessionHandle session, LogicalExtent extent) async {
    _stopRecycler();
    _held.releaseAll();
    await session.resize(extent);
    _ring++;
  }

  @override
  Future<bool> present(RenderSessionHandle session) async {
    _releaseFree();
    final frame = session.acquireFrame();
    if (frame == null) return false;
    final int slot;
    try {
      slot = frame.withIoSurface((view) {
        DarwinPlugin.presentTexture(
          _textureId,
          ring: _ring,
          slot: view.slot,
          surface: view.surface.address,
        );
        return view.slot;
      });
    } on Object {
      frame.release(const GpuSync());
      rethrow;
    }
    _held.add(slot, frame);
    _scheduleRecycle();
    return true;
  }

  void _releaseFree() =>
      _held.releaseFree((slot) => DarwinPlugin.slotInUse(_textureId, slot));

  /// Checks for free slots while every slot is held, as MapLibre then waits
  /// for one to render the next frame. With a slot free, the next present
  /// releases what it can, and an idle map polls nothing.
  void _scheduleRecycle() {
    if (_recycler != null || _held.length < ringSlotCount) return;
    _recycler = Timer.periodic(_recycleInterval, (_) {
      _releaseFree();
      if (_held.length < ringSlotCount) _stopRecycler();
    });
  }

  void _stopRecycler() {
    _recycler?.cancel();
    _recycler = null;
  }

  @override
  Future<void> beforeRelease(RenderSessionHandle session) async {
    _stopRecycler();
    _held.releaseAll();
  }

  /// Unregisters the texture while the map sleeps: Flutter keeps every
  /// surface it sampled while the texture is registered, and iOS terminates
  /// a hidden app whose GPU memory stays high
  /// (maplibre/maplibre-native-ffi#1807).
  @override
  void releaseTexture() => _disposeTexture();

  /// Registers a new texture for the next session.
  @override
  void restoreTexture() {
    if (_registered) return;
    _textureId = DarwinPlugin.createTexture();
    _registered = true;
  }

  @override
  void dispose() {
    _stopRecycler();
    _disposeTexture();
  }

  void _disposeTexture() {
    if (!_registered) return;
    _registered = false;
    DarwinPlugin.disposeTexture(_textureId);
  }
}
