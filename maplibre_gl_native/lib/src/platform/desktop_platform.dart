// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// Adapted from flutter-maplibre (packages/maplibre_native/lib/src/desktop),
// under the BSD 3-Clause License:
// https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:maplibre_gl_native/src/desktop/desktop_plugin.dart';
import 'package:maplibre_gl_native/src/desktop/desktop_targets.dart';
import 'package:maplibre_gl_native/src/location/device_location.dart';
import 'package:maplibre_gl_native/src/platform/frame_target.dart';
import 'package:maplibre_gl_native/src/platform/native_platform.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart';

/// Windows and Linux: maps render through Vulkan, on the GPU that Flutter
/// renders on, into a ring of images that Flutter's graphics API shares
/// without a CPU copy: DXGI shared textures on Windows, and images whose
/// memory OpenGL imports on Linux. Where the GPU can't share them, each frame
/// is read back to the CPU into a pixel buffer texture.
final class DesktopPlatform implements NativePlatform {
  /// The C library needs no setup on Windows and Linux.
  @override
  void initialize() {}

  /// A file in the user's application data directory, which the engine
  /// shares with no other, as maplibre_gl has no other engine here:
  ///
  /// - Windows: `%LOCALAPPDATA%\<executable name>\mbgl-offline.db`.
  /// - Linux: `$XDG_DATA_HOME/<application id>/mbgl-offline.db`, where
  ///   `$XDG_DATA_HOME` defaults to `~/.local/share` and the application id
  ///   is the GTK application's (`APPLICATION_ID` in the app's
  ///   `linux/CMakeLists.txt`), or else the program name.
  @override
  late final String databasePath = DesktopPlugin.databasePath();

  /// The Vulkan device on Flutter's GPU that maps and snapshots render with,
  /// for the life of the process, or why there is none.
  late final (GpuDeviceHandle?, String?) _gpuDevice = _createGpuDevice();

  /// The Vulkan device on Flutter's GPU, or null where there is none, so a
  /// map renders on the platform's default device.
  @override
  GpuDeviceHandle? get device => _gpuDevice.$1;

  var _reportedFallback = false;

  /// Windows and Linux have no location service the engine reads.
  @override
  LocationBackend createLocationBackend() => const NoLocationBackend();

  @override
  FrameTarget createTarget(LogicalExtent extent) {
    final (target, unavailable) = _zeroCopyTarget();
    if (target != null) return target;
    if (!_reportedFallback) {
      _reportedFallback = true;
      debugPrint(
        'maplibre_gl_native: zero-copy textures are unavailable '
        '($unavailable), so frames are copied through the CPU.',
      );
    }
    return PixelBufferTarget(DesktopPlugin.createPixelTexture(), device);
  }

  static (GpuDeviceHandle?, String?) _createGpuDevice() {
    final (id, unavailable) = DesktopPlugin.gpuId();
    if (id == null) return (null, unavailable);
    try {
      return (
        GpuDeviceHandle.create(
          options: Platform.isWindows
              ? GpuDeviceOptions(backend: RenderBackend.vulkan, adapterLuid: id)
              : GpuDeviceOptions(
                  backend: RenderBackend.vulkan,
                  adapterUuid: id,
                ),
        ),
        null,
      );
    } on MaplibreException catch (error) {
      return (null, "no Vulkan device on Flutter's GPU: $error");
    }
  }

  (FrameTarget?, String?) _zeroCopyTarget() {
    final (device, unavailable) = _gpuDevice;
    if (device == null) return (null, unavailable);
    final kind = Platform.isWindows
        ? GpuExportKindFlag.dxgiSharedHandle
        : GpuExportKindFlag.opaqueFd;
    final GpuDeviceCapabilities capabilities;
    try {
      capabilities = device.getCapabilities();
    } on MaplibreException catch (error) {
      return (null, "the Vulkan device's capabilities are unknown: $error");
    }
    if (!capabilities.exportKinds.contains(kind)) {
      return (null, "Flutter's GPU can't share the map's images");
    }
    if (Platform.isWindows) {
      final (id, error) = DesktopPlugin.createSharedTexture();
      if (id == null) return (null, error);
      return (DxgiRingTarget(id, device), null);
    }
    final (id, error) = DesktopPlugin.createGpuTexture();
    if (id == null) return (null, error);
    return (GlRingTarget(id, device), null);
  }
}
