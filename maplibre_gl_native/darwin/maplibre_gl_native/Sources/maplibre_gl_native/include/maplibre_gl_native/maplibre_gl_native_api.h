// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// Adapted from flutter-maplibre (packages/maplibre_native/darwin), under the
// BSD 3-Clause License: https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE
//
// C API of the maplibre_gl_native iOS plugin, which Dart calls through
// dart:ffi in lib/src/ios/ios_plugin.dart.
//
// Dart finds the functions through +[MapLibreGlNativePlugin symbols], which
// it calls through the Objective-C runtime, rather than through dlsym:
// Swift Package Manager links the plugin statically into the app, and release
// builds strip global symbols.
//
// Every texture function takes the |engine_id| of the calling isolate,
// `PlatformDispatcher.instance.engineId`. Each Flutter engine registers a
// plugin of its own, with its own texture registry, and its texture ids only
// name textures of that engine.
//
// Functions that can fail return false or -1 and write a null-terminated
// message to |error|, of |error_size| bytes, when it is not null. Dart calls
// them on its UI thread.

#ifndef MAPLIBRE_GL_NATIVE_API_H_
#define MAPLIBRE_GL_NATIVE_API_H_

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#if defined(__cplusplus)
extern "C" {
#endif

// A function of this API and its name, as +[MapLibreGlNativePlugin symbols]
// lists them. The list ends with an entry whose name is null.
typedef struct MapLibreGlNativeSymbol {
  const char* name;
  void* address;
} MapLibreGlNativeSymbol;

// The database file of the ambient cache and offline regions: the one
// MLNOfflineStorage of MapLibre iOS uses, so both engines share it. Creates
// its directory. The string lives as long as the process. Null on failure.
const char* maplibre_gl_native_database_path(void);

// Registers a texture that shows the frames of a ring of IOSurfaces, which
// the C library allocates and renders into, and returns its Flutter texture
// id, or -1 on failure.
int64_t maplibre_gl_native_create_texture(int64_t engine_id, char* error,
                                          size_t error_size);

// Makes the finished frame in the IOSurfaceRef |surface|, at |slot| of the
// ring |ring|, the one Flutter shows next, without a copy. |ring| changes
// when the ring's surfaces do; the plugin wraps each surface in a pixel
// buffer once. The frame must stay acquired until
// maplibre_gl_native_texture_slot_in_use reports the slot free.
bool maplibre_gl_native_present_texture(int64_t engine_id, int64_t texture_id,
                                        uint32_t ring, uint32_t slot,
                                        void* surface, char* error,
                                        size_t error_size);

// Whether Flutter may still sample |slot|: it is the presented slot, or one
// of the last two that Flutter took.
bool maplibre_gl_native_texture_slot_in_use(int64_t engine_id,
                                            int64_t texture_id, uint32_t slot);

// Unregisters a texture. Flutter's texture cache lets go of its frames about
// two seconds later, when the plugin has it flushed.
void maplibre_gl_native_dispose_texture(int64_t engine_id, int64_t texture_id);

#if defined(__cplusplus)
}  // extern "C"
#endif

#endif  // MAPLIBRE_GL_NATIVE_API_H_
