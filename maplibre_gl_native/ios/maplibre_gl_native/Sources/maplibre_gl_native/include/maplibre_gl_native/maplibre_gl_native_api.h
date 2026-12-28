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

// The device location, from Core Location on the main thread. Each callback
// may come from any thread.

// A location: latitude, longitude, altitude, course, speed, horizontal and
// vertical accuracy, and the time in milliseconds since the epoch, as Core
// Location gives them, invalid values included.
typedef void (*MapLibreGlNativeLocationCallback)(
    double latitude, double longitude, double altitude, double course,
    double speed, double horizontal_accuracy, double vertical_accuracy,
    double time);

// A heading: true and magnetic heading, accuracy, the raw geomagnetic x, y
// and z, and the time in milliseconds since the epoch.
typedef void (*MapLibreGlNativeHeadingCallback)(double true_heading,
                                                double magnetic_heading,
                                                double accuracy, double x,
                                                double y, double z,
                                                double time);

// Starts the location updates, or changes their settings, as MLNMapView
// does: it asks for "when in use" authorization if the user hasn't decided
// yet, and the updates start once the app has it.
void maplibre_gl_native_location_start(MapLibreGlNativeLocationCallback callback,
                                       bool high_accuracy,
                                       double distance_filter);
void maplibre_gl_native_location_stop(void);
void maplibre_gl_native_heading_start(MapLibreGlNativeHeadingCallback callback);
void maplibre_gl_native_heading_stop(void);

// Writes the last location Core Location knows into the 8 values of |out|,
// in the order of MapLibreGlNativeLocationCallback. Returns false without
// one.
bool maplibre_gl_native_location_last(double *out);

#if defined(__cplusplus)
}  // extern "C"
#endif

#endif  // MAPLIBRE_GL_NATIVE_API_H_
