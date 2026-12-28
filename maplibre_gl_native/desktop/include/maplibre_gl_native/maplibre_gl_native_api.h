// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// Adapted from flutter-maplibre (packages/maplibre_native/desktop), under the
// BSD 3-Clause License: https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE
//
// C API of the maplibre_gl_native Windows and Linux plugins, which Dart calls
// through dart:ffi in lib/src/desktop/desktop_plugin.dart.
//
// MapLibre renders through Vulkan on a device that the C library creates on
// Flutter's GPU, which maplibre_gl_native_gpu_id names, into a ring of
// textures that the library allocates and exports. On Windows they are DXGI
// shared textures, and the plugin copies each frame into a texture that
// Flutter shows. On Linux they are images whose memory the plugin imports into
// Flutter's OpenGL context as opaque file descriptors, and Flutter samples
// them directly. Each platform defines only its own functions, which Dart
// calls only there.
//
// Every texture function takes the |engine_id| of the calling isolate,
// `PlatformDispatcher.instance.engineId`. Each Flutter engine registers a
// plugin of its own, with its own texture registrar, and its texture ids only
// name textures of that engine.
//
// Functions that can fail return false or -1 and write a null-terminated
// message to |error|, of |error_size| bytes, when it is not null. Dart calls
// them on its UI thread; the plugin registers on the platform thread.

#ifndef MAPLIBRE_GL_NATIVE_API_H_
#define MAPLIBRE_GL_NATIVE_API_H_

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32)
#ifdef FLUTTER_PLUGIN_IMPL
#define MAPLIBRE_GL_NATIVE_EXPORT __declspec(dllexport)
#else
#define MAPLIBRE_GL_NATIVE_EXPORT __declspec(dllimport)
#endif
#else
#define MAPLIBRE_GL_NATIVE_EXPORT __attribute__((visibility("default")))
#endif

#if defined(__cplusplus)
extern "C" {
#endif

// The database file of the ambient cache and offline regions, in the user's
// application data directory. Creates its directory. The UTF-8 string lives as
// long as the process. Null on failure.
//
// Windows: %LOCALAPPDATA%\<executable name>\mbgl-offline.db.
// Linux: $XDG_DATA_HOME/<application id>/mbgl-offline.db, where
// $XDG_DATA_HOME defaults to ~/.local/share and the application id falls back
// to the program name.
MAPLIBRE_GL_NATIVE_EXPORT const char* maplibre_gl_native_database_path(void);

// Writes the ID of the GPU that Flutter renders on to |out_id|, of
// |capacity| bytes, and returns its size: the 8-byte adapter LUID on Windows,
// the 16-byte device UUID that OpenGL reports on Linux. Returns -1 when
// frames can't reach Flutter without a CPU copy, or when
// MAPLIBRE_GL_NATIVE_DISABLE_ZERO_COPY is set.
MAPLIBRE_GL_NATIVE_EXPORT int32_t maplibre_gl_native_gpu_id(int64_t engine_id,
                                                            uint8_t* out_id,
                                                            size_t capacity,
                                                            char* error,
                                                            size_t error_size);

// Registers a CPU pixel buffer texture and returns its Flutter texture id, or
// -1 when the plugin of |engine_id| is not registered.
MAPLIBRE_GL_NATIVE_EXPORT int64_t
maplibre_gl_native_create_pixel_texture(int64_t engine_id);

// Copies |height| rows of |width| RGBA8 pixels, |stride| bytes apart, into a
// pixel buffer texture and marks a new frame available.
MAPLIBRE_GL_NATIVE_EXPORT bool maplibre_gl_native_update_pixel_texture(
    int64_t engine_id, int64_t texture_id, uint32_t width, uint32_t height,
    uint32_t stride, const uint8_t* pixels, size_t length, char* error,
    size_t error_size);

// Unregisters a texture of any kind.
MAPLIBRE_GL_NATIVE_EXPORT void maplibre_gl_native_dispose_texture(
    int64_t engine_id, int64_t texture_id);

// Windows: registers a texture that shows the frames of a ring of DXGI
// shared textures, and returns its Flutter texture id, or -1.
MAPLIBRE_GL_NATIVE_EXPORT int64_t maplibre_gl_native_create_shared_texture(
    int64_t engine_id, char* error, size_t error_size);

// Windows: copies the finished frame in the DXGI shared texture |handle|, an
// NT handle, into the texture that Flutter shows, before it returns. |ring|
// changes when the ring's textures do, and |slot| is the texture's index in
// the ring; the plugin opens each texture of a ring once.
MAPLIBRE_GL_NATIVE_EXPORT bool maplibre_gl_native_present_shared_texture(
    int64_t engine_id, int64_t texture_id, uint32_t ring, uint32_t slot,
    uint64_t handle, char* error, size_t error_size);

// Linux: registers a zero-copy texture whose frames come from the library's
// ring of images with exportable memory, and returns its Flutter texture id,
// or -1 when Flutter's OpenGL context can't import that memory.
MAPLIBRE_GL_NATIVE_EXPORT int64_t maplibre_gl_native_create_gpu_texture(
    int64_t engine_id, char* error, size_t error_size);

// Linux: has Flutter sample the finished frame at |slot| of the ring |ring|,
// an image of |width| x |height| pixels in RGBA8 whose memory of |size| bytes
// the opaque file descriptor |fd| exports. The plugin imports a duplicate of
// |fd| the first time it sees a slot of a ring, so the caller keeps its own.
// |dedicated| says whether the memory belongs to the image alone. The slot
// stays in use until maplibre_gl_native_gpu_texture_slot_in_use reports it
// free; a new |ring| retires the slots of the previous one.
MAPLIBRE_GL_NATIVE_EXPORT bool maplibre_gl_native_present_gpu_texture(
    int64_t engine_id, int64_t texture_id, uint32_t ring, uint32_t slot,
    int32_t fd, uint64_t size, bool dedicated, uint32_t width, uint32_t height,
    char* error, size_t error_size);

// Linux: whether Flutter may still sample |slot| of a GPU texture. False for
// a texture that does not exist.
MAPLIBRE_GL_NATIVE_EXPORT bool maplibre_gl_native_gpu_texture_slot_in_use(
    int64_t engine_id, int64_t texture_id, uint32_t slot);

#if defined(__cplusplus)
}  // extern "C"
#endif

#endif  // MAPLIBRE_GL_NATIVE_API_H_
