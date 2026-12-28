// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// Adapted from flutter-maplibre (packages/maplibre_native/lib/src/darwin),
// under the BSD 3-Clause License:
// https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE

import 'dart:ffi';
import 'dart:ui' show PlatformDispatcher;

import 'package:ffi/ffi.dart';

/// One entry of `+[MapLibreGlNativePlugin symbols]`.
final class _Symbol extends Struct {
  external Pointer<Utf8> name;
  external Pointer<Void> address;
}

/// The iOS and macOS plugin, called through its C API in
/// `darwin/maplibre_gl_native/Sources/maplibre_gl_native/include/maplibre_gl_native/maplibre_gl_native_api.h`.
abstract final class DarwinPlugin {
  /// The C API by name, from the table of `+[MapLibreGlNativePlugin symbols]`.
  ///
  /// Swift Package Manager links the plugin statically into the app, whose
  /// release builds strip global symbols, so `DynamicLibrary.process()` can't
  /// find its functions. The Objective-C runtime finds the class by name
  /// regardless.
  static final Map<String, Pointer<Void>> _symbols = () {
    final process = DynamicLibrary.process();
    final getClass = process
        .lookupFunction<
          Pointer<Void> Function(Pointer<Utf8>),
          Pointer<Void> Function(Pointer<Utf8>)
        >('objc_getClass');
    final registerName = process
        .lookupFunction<
          Pointer<Void> Function(Pointer<Utf8>),
          Pointer<Void> Function(Pointer<Utf8>)
        >('sel_registerName');
    // objc_msgSend takes the signature of the method it calls.
    final sendSymbols = process
        .lookupFunction<
          Pointer<_Symbol> Function(Pointer<Void>, Pointer<Void>),
          Pointer<_Symbol> Function(Pointer<Void>, Pointer<Void>)
        >('objc_msgSend');
    return using((arena) {
      final pluginClass = getClass(
        'MapLibreGlNativePlugin'.toNativeUtf8(allocator: arena),
      );
      if (pluginClass == nullptr) {
        throw StateError('The maplibre_gl_native plugin is not linked.');
      }
      final table = sendSymbols(
        pluginClass,
        registerName('symbols'.toNativeUtf8(allocator: arena)),
      );
      return {
        for (var i = 0; table[i].name != nullptr; i++)
          table[i].name.toDartString(): table[i].address,
      };
    });
  }();

  /// A function of the C API by name, for the files that bind the rest of it.
  static Pointer<NativeFunction<T>> lookup<T extends Function>(String name) =>
      _lookup<T>(name);

  static Pointer<NativeFunction<T>> _lookup<T extends Function>(String name) =>
      (_symbols[name] ??
              (throw StateError('The iOS plugin has no function $name.')))
          .cast();

  static final Pointer<Utf8> Function() _databasePath =
      _lookup<Pointer<Utf8> Function()>(
        'maplibre_gl_native_database_path',
      ).asFunction<Pointer<Utf8> Function()>();

  static final int Function(int, Pointer<Utf8>, int) _createTexture =
      _lookup<Int64 Function(Int64, Pointer<Utf8>, Size)>(
        'maplibre_gl_native_create_texture',
      ).asFunction<int Function(int, Pointer<Utf8>, int)>();

  static final bool Function(
    int,
    int,
    int,
    int,
    Pointer<Void>,
    Pointer<Utf8>,
    int,
  )
  _presentTexture =
      _lookup<
            Bool Function(
              Int64,
              Int64,
              Uint32,
              Uint32,
              Pointer<Void>,
              Pointer<Utf8>,
              Size,
            )
          >('maplibre_gl_native_present_texture')
          .asFunction<
            bool Function(int, int, int, int, Pointer<Void>, Pointer<Utf8>, int)
          >();

  static final bool Function(int, int, int) _slotInUse =
      _lookup<Bool Function(Int64, Int64, Uint32)>(
        'maplibre_gl_native_texture_slot_in_use',
      ).asFunction<bool Function(int, int, int)>();

  static final void Function(int, int) _disposeTexture =
      _lookup<Void Function(Int64, Int64)>(
        'maplibre_gl_native_dispose_texture',
      ).asFunction<void Function(int, int)>();

  static int get _engineId => PlatformDispatcher.instance.engineId!;

  static const _errorSize = 512;

  /// Runs [call] with an error buffer, and throws its message when [failed]
  /// answers true for the result.
  static R _check<R>(
    R Function(Pointer<Utf8> error, int errorSize) call,
    bool Function(R result) failed,
  ) => using((arena) {
    final error = arena<Uint8>(_errorSize).cast<Utf8>();
    final result = call(error, _errorSize);
    if (failed(result)) {
      final message = error.cast<Uint8>().value == 0
          ? 'unknown error'
          : error.toDartString();
      throw StateError('maplibre_gl_native: $message');
    }
    return result;
  });

  /// The database file of MapLibre iOS, whose directory exists.
  static String databasePath() {
    final path = _databasePath();
    if (path == nullptr) {
      throw StateError('maplibre_gl_native: no Application Support directory.');
    }
    return path.toDartString();
  }

  /// Registers a texture that shows a ring of IOSurfaces and returns its
  /// Flutter texture id.
  static int createTexture() => _check(
    (error, size) => _createTexture(_engineId, error, size),
    (id) => id < 0,
  );

  /// Makes the finished frame in the IOSurfaceRef at [surface], at [slot] of
  /// [ring], the one Flutter shows next. The frame stays acquired until
  /// [slotInUse] reports its slot free.
  static void presentTexture(
    int textureId, {
    required int ring,
    required int slot,
    required int surface,
  }) => _check<bool>(
    (error, size) => _presentTexture(
      _engineId,
      textureId,
      ring,
      slot,
      Pointer.fromAddress(surface),
      error,
      size,
    ),
    (presented) => !presented,
  );

  /// Whether Flutter may still sample [slot] of a texture.
  static bool slotInUse(int textureId, int slot) =>
      _slotInUse(_engineId, textureId, slot);

  /// Unregisters a texture.
  static void disposeTexture(int textureId) =>
      _disposeTexture(_engineId, textureId);
}
