// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// Adapted from flutter-maplibre (packages/maplibre_native/lib/src/desktop),
// under the BSD 3-Clause License:
// https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show PlatformDispatcher;

import 'package:ffi/ffi.dart';

/// The Windows and Linux plugin, called through its C API in
/// `desktop/include/maplibre_gl_native/maplibre_gl_native_api.h`. Each
/// platform's plugin library exports the shared functions and its own, which
/// are looked up on first use.
abstract final class DesktopPlugin {
  /// The plugin library, which the app links, so it is loaded already.
  static final DynamicLibrary _library = DynamicLibrary.open(
    Platform.isWindows
        ? 'maplibre_gl_native_plugin.dll'
        : 'libmaplibre_gl_native_plugin.so',
  );

  static final Pointer<Utf8> Function() _databasePath = _library
      .lookupFunction<Pointer<Utf8> Function(), Pointer<Utf8> Function()>(
        'maplibre_gl_native_database_path',
      );

  static final int Function(int, Pointer<Uint8>, int, Pointer<Utf8>, int)
  _gpuId = _library
      .lookupFunction<
        Int32 Function(Int64, Pointer<Uint8>, Size, Pointer<Utf8>, Size),
        int Function(int, Pointer<Uint8>, int, Pointer<Utf8>, int)
      >('maplibre_gl_native_gpu_id');

  static final int Function(int) _createPixelTexture = _library
      .lookupFunction<Int64 Function(Int64), int Function(int)>(
        'maplibre_gl_native_create_pixel_texture',
      );

  static final bool Function(
    int,
    int,
    int,
    int,
    int,
    Pointer<Uint8>,
    int,
    Pointer<Utf8>,
    int,
  )
  _updatePixelTexture = _library
      .lookupFunction<
        Bool Function(
          Int64,
          Int64,
          Uint32,
          Uint32,
          Uint32,
          Pointer<Uint8>,
          Size,
          Pointer<Utf8>,
          Size,
        ),
        bool Function(
          int,
          int,
          int,
          int,
          int,
          Pointer<Uint8>,
          int,
          Pointer<Utf8>,
          int,
        )
      >('maplibre_gl_native_update_pixel_texture');

  static final void Function(int, int) _disposeTexture = _library
      .lookupFunction<Void Function(Int64, Int64), void Function(int, int)>(
        'maplibre_gl_native_dispose_texture',
      );

  static final int Function(int, Pointer<Utf8>, int) _createSharedTexture =
      _library.lookupFunction<
        Int64 Function(Int64, Pointer<Utf8>, Size),
        int Function(int, Pointer<Utf8>, int)
      >('maplibre_gl_native_create_shared_texture');

  static final bool Function(int, int, int, int, int, Pointer<Utf8>, int)
  _presentSharedTexture = _library
      .lookupFunction<
        Bool Function(
          Int64,
          Int64,
          Uint32,
          Uint32,
          Uint64,
          Pointer<Utf8>,
          Size,
        ),
        bool Function(int, int, int, int, int, Pointer<Utf8>, int)
      >('maplibre_gl_native_present_shared_texture');

  static final int Function(int, Pointer<Utf8>, int) _createGpuTexture =
      _library.lookupFunction<
        Int64 Function(Int64, Pointer<Utf8>, Size),
        int Function(int, Pointer<Utf8>, int)
      >('maplibre_gl_native_create_gpu_texture');

  static final bool Function(
    int,
    int,
    int,
    int,
    int,
    int,
    bool,
    int,
    int,
    Pointer<Utf8>,
    int,
  )
  _presentGpuTexture = _library
      .lookupFunction<
        Bool Function(
          Int64,
          Int64,
          Uint32,
          Uint32,
          Int32,
          Uint64,
          Bool,
          Uint32,
          Uint32,
          Pointer<Utf8>,
          Size,
        ),
        bool Function(
          int,
          int,
          int,
          int,
          int,
          int,
          bool,
          int,
          int,
          Pointer<Utf8>,
          int,
        )
      >('maplibre_gl_native_present_gpu_texture');

  static final bool Function(int, int, int) _gpuTextureSlotInUse = _library
      .lookupFunction<
        Bool Function(Int64, Int64, Uint32),
        bool Function(int, int, int)
      >('maplibre_gl_native_gpu_texture_slot_in_use');

  static int get _engineId => PlatformDispatcher.instance.engineId!;

  static const _errorSize = 1024;

  /// Runs [call] with an error buffer and returns its result, with the
  /// message it wrote when [failed] answers true for the result.
  static (R, String?) _withError<R>(
    R Function(Pointer<Utf8> error, int errorSize) call,
    bool Function(R result) failed,
  ) => using((arena) {
    final error = arena<Uint8>(_errorSize).cast<Utf8>();
    final result = call(error, _errorSize);
    if (!failed(result)) return (result, null);
    final message = error.cast<Uint8>().value == 0
        ? 'unknown error'
        : error.toDartString();
    return (result, message);
  });

  /// Like [_withError], but throws the message.
  static R _check<R>(
    R Function(Pointer<Utf8> error, int errorSize) call,
    bool Function(R result) failed,
  ) {
    final (result, message) = _withError(call, failed);
    if (message != null) throw StateError('maplibre_gl_native: $message');
    return result;
  }

  /// The database file in the user's application data directory, whose
  /// directory exists.
  static String databasePath() {
    final path = _databasePath();
    if (path == nullptr) {
      throw StateError('maplibre_gl_native: no application data directory.');
    }
    return path.toDartString();
  }

  /// The ID of the GPU that Flutter renders on (the adapter LUID on Windows,
  /// the OpenGL device UUID on Linux), or the reason frames can't reach
  /// Flutter without a CPU copy.
  static (Uint8List?, String?) gpuId() => using((arena) {
    const capacity = 16;
    final id = arena<Uint8>(capacity);
    final (size, message) = _withError(
      (error, errorSize) => _gpuId(_engineId, id, capacity, error, errorSize),
      (size) => size < 0,
    );
    if (message != null) return (null, message);
    return (Uint8List.fromList(id.asTypedList(size)), null);
  });

  /// Registers a pixel buffer texture and returns its Flutter texture id.
  static int createPixelTexture() {
    final id = _createPixelTexture(_engineId);
    if (id < 0) {
      throw StateError('maplibre_gl_native: the plugin is not registered.');
    }
    return id;
  }

  /// Copies an RGBA8 frame of [height] rows of [width] pixels, [stride]
  /// bytes apart, into a pixel buffer texture.
  static void updatePixelTexture(
    int textureId, {
    required int width,
    required int height,
    required int stride,
    required Uint8List pixels,
  }) => using((arena) {
    final buffer = arena<Uint8>(pixels.length)
      ..asTypedList(pixels.length).setAll(0, pixels);
    _check(
      (error, errorSize) => _updatePixelTexture(
        _engineId,
        textureId,
        width,
        height,
        stride,
        buffer,
        pixels.length,
        error,
        errorSize,
      ),
      (ok) => !ok,
    );
  });

  /// Windows: registers a texture that shows a ring of DXGI shared textures,
  /// or returns the reason it is unavailable.
  static (int?, String?) createSharedTexture() {
    final (id, message) = _withError(
      (error, errorSize) => _createSharedTexture(_engineId, error, errorSize),
      (id) => id < 0,
    );
    return message == null ? (id, null) : (null, message);
  }

  /// Windows: copies the finished frame in the DXGI shared texture [handle],
  /// at [slot] of the ring [ring], into the texture that Flutter shows,
  /// before it returns.
  static void presentSharedTexture(
    int textureId, {
    required int ring,
    required int slot,
    required int handle,
  }) {
    _check(
      (error, errorSize) => _presentSharedTexture(
        _engineId,
        textureId,
        ring,
        slot,
        handle,
        error,
        errorSize,
      ),
      (ok) => !ok,
    );
  }

  /// Linux: registers a zero-copy texture whose images Flutter's OpenGL
  /// context imports, or returns the reason it is unavailable on this GPU.
  static (int?, String?) createGpuTexture() {
    final (id, message) = _withError(
      (error, errorSize) => _createGpuTexture(_engineId, error, errorSize),
      (id) => id < 0,
    );
    return message == null ? (id, null) : (null, message);
  }

  /// Linux: has Flutter sample the finished frame at [slot] of the ring
  /// [ring], whose memory is the file descriptor [fd] of [size] bytes, until
  /// [slotInUse] reports it free. The plugin imports a duplicate of [fd] the
  /// first time it sees a slot of a ring.
  static void presentGpuTexture(
    int textureId, {
    required int ring,
    required int slot,
    required int fd,
    required int size,
    required bool dedicated,
    required int width,
    required int height,
  }) {
    _check(
      (error, errorSize) => _presentGpuTexture(
        _engineId,
        textureId,
        ring,
        slot,
        fd,
        size,
        dedicated,
        width,
        height,
        error,
        errorSize,
      ),
      (ok) => !ok,
    );
  }

  /// Linux: whether Flutter may still sample [slot] of a GPU texture.
  static bool slotInUse(int textureId, int slot) =>
      _gpuTextureSlotInUse(_engineId, textureId, slot);

  /// Unregisters a texture of any kind.
  static void disposeTexture(int textureId) =>
      _disposeTexture(_engineId, textureId);
}
