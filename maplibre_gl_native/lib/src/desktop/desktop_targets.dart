// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// Adapted from flutter-maplibre (packages/maplibre_native/lib/src/desktop and
// RingTarget in packages/maplibre_native/lib/src/frame_target.dart), under the
// BSD 3-Clause License:
// https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE

import 'dart:async';

import 'package:maplibre_gl_native/src/desktop/desktop_plugin.dart';
import 'package:maplibre_gl_native/src/platform/frame_target.dart';
import 'package:maplibre_gl_native/src/platform/native_platform.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart';

/// How often a Linux target checks whether Flutter let go of a replaced
/// frame, while every slot is held and MapLibre waits for one.
const _recycleInterval = Duration(milliseconds: 4);

/// A target whose texture shows a ring of [ringSlotCount] images that the C
/// library allocates on [device] and exports as [exportKind]. Each attach and
/// each resize makes a new ring, which [ring] counts, so the plugin knows
/// when the images of a slot change.
abstract base class _RingTarget extends FrameTarget {
  _RingTarget(this.textureId, this.device);

  @override
  final int textureId;

  /// The Vulkan device on Flutter's GPU.
  final GpuDeviceHandle device;

  /// How the ring shares its images with the plugin.
  GpuExportKindFlag get exportKind;

  /// The number of the map's current ring.
  var ring = 0;

  @override
  Future<void> attach(
    MapHandle map,
    LogicalExtent extent,
    RenderAttachOptions options,
  ) {
    ring++;
    return map.attachTarget(
      RenderTarget.exportedRing(
        ExportedRingTarget(
          logicalSize: logicalSize(extent),
          textureCount: ringSlotCount,
          exportKinds: exportKind,
        ),
      ),
      // Each frame finishes on the GPU before it can be acquired, since
      // neither Flutter nor the plugin waits on a GPU sync.
      options.copyWith(producerSyncKinds: GpuSyncKindFlag.cpuComplete),
      device: device,
    );
  }

  /// The map no longer touches the ring.
  @override
  void dispose() => DesktopPlugin.disposeTexture(textureId);
}

/// Windows: renders through Vulkan into a ring of DXGI shared textures. The
/// plugin copies each frame on the GPU into a texture that Flutter shows,
/// before the frame is released, so no frame stays acquired.
final class DxgiRingTarget extends _RingTarget {
  DxgiRingTarget(super.textureId, super.device);

  @override
  GpuExportKindFlag get exportKind => GpuExportKindFlag.dxgiSharedHandle;

  /// Flutter keeps showing the old ring's copy until a frame of the new one
  /// arrives.
  @override
  Future<void> resize(MapHandle map, LogicalExtent extent) async {
    await map.resize(extent);
    ring++;
  }

  @override
  Future<bool> present(MapHandle map) async {
    final frame = map.acquireFrame();
    if (frame == null) return false;
    try {
      final slot = frame.getInfo().slot;
      frame.withTexture(AcquiredFrameTextureKind.dxgiSharedTexture, (texture) {
        if (texture is! ScopedAcquiredFrameTextureDxgiSharedTexture) {
          throw StateError('The frame has no DXGI shared texture.');
        }
        DesktopPlugin.presentSharedTexture(
          textureId,
          ring: ring,
          slot: slot,
          handle: texture.value.handle.address,
        );
      });
    } finally {
      // The copy completed before the plugin returned.
      frame.release(const GpuSync());
    }
    return true;
  }
}

/// Linux: renders through Vulkan into a ring of images whose memory Flutter's
/// OpenGL context imports and samples directly, without a copy. So the frame
/// on screen stays acquired, and a frame it replaced is released once
/// Flutter no longer samples its slot.
final class GlRingTarget extends _RingTarget {
  GlRingTarget(super.textureId, super.device);

  @override
  GpuExportKindFlag get exportKind => GpuExportKindFlag.opaqueFd;

  final _held = HeldFrames<AcquiredFrameHandle>(
    // The frame's GPU writes completed before it was acquired, and Flutter
    // reads it no more.
    (frame) => frame.release(const GpuSync()),
  );

  Timer? _recycler;

  /// The map resizes only while it holds no frame, so the held frames go
  /// first. Flutter keeps showing the old ring's image, whose memory OpenGL
  /// keeps, until a frame of the new ring arrives.
  @override
  Future<void> resize(MapHandle map, LogicalExtent extent) async {
    _stopRecycler();
    _held.releaseAll();
    await map.resize(extent);
    ring++;
  }

  @override
  Future<bool> present(MapHandle map) async {
    _releaseFree();
    final frame = map.acquireFrame();
    if (frame == null) return false;
    final int slot;
    try {
      final info = frame.getInfo();
      slot = info.slot;
      frame.withTexture(AcquiredFrameTextureKind.opaqueFd, (texture) {
        if (texture is! ScopedAcquiredFrameTextureOpaqueFd) {
          throw StateError('The frame has no opaque fd.');
        }
        final view = texture.value;
        DesktopPlugin.presentGpuTexture(
          textureId,
          ring: ring,
          slot: slot,
          fd: view.fd,
          size: view.allocationSize,
          dedicated: view.dedicated,
          width: info.width,
          height: info.height,
        );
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
      _held.releaseFree((slot) => DesktopPlugin.slotInUse(textureId, slot));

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
  Future<void> beforeDetach(MapHandle map) async {
    _stopRecycler();
    _held.releaseAll();
  }

  @override
  void dispose() {
    _stopRecycler();
    super.dispose();
  }
}

/// Renders offscreen and reads each frame back to the CPU into a pixel
/// buffer texture, where the GPU can't share its images with Flutter. On
/// [device], or the platform's default one when it is null.
final class PixelBufferTarget extends FrameTarget {
  PixelBufferTarget(this.textureId, this.device);

  @override
  final int textureId;

  final GpuDeviceHandle? device;

  @override
  Future<void> attach(
    MapHandle map,
    LogicalExtent extent,
    RenderAttachOptions options,
  ) => map.attachTarget(
    RenderTarget.offscreen(OffscreenTarget(logicalSize: logicalSize(extent))),
    options,
    device: device,
  );

  @override
  Future<void> resize(MapHandle map, LogicalExtent extent) =>
      map.resize(extent);

  @override
  Future<bool> present(MapHandle map) async {
    final TextureReadbackResult image;
    try {
      image = await map.readTexture();
    } on MaplibreException catch (error) {
      // A resize ran after the frame was rendered, so the map has no
      // frame to read yet: like a ring with no frame, wait for the next one.
      if (error.status == Status.invalidState) return false;
      rethrow;
    }
    DesktopPlugin.updatePixelTexture(
      textureId,
      width: image.info.width,
      height: image.info.height,
      stride: image.info.stride,
      pixels: image.data,
    );
    return true;
  }

  @override
  void dispose() => DesktopPlugin.disposeTexture(textureId);
}
