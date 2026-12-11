// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// Adapted from flutter-maplibre (packages/maplibre_native/linux), under the
// BSD 3-Clause License: https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE
//
// Flutter derives this file's name, and the name of the function below, from
// the plugin class, MapLibreGlNativePlugin, which it splits at each capital
// letter.

#ifndef MAPLIBRE_GL_NATIVE_PLUGIN_H_
#define MAPLIBRE_GL_NATIVE_PLUGIN_H_

#include <flutter_linux/flutter_linux.h>

G_BEGIN_DECLS

#ifdef FLUTTER_PLUGIN_IMPL
#define FLUTTER_PLUGIN_EXPORT __attribute__((visibility("default")))
#else
#define FLUTTER_PLUGIN_EXPORT
#endif

// Registers the maplibre_gl_native Linux plugin. Dart reaches it through the
// C API in desktop/include/maplibre_gl_native/maplibre_gl_native_api.h, never
// through a channel.
FLUTTER_PLUGIN_EXPORT void map_libre_gl_native_plugin_register_with_registrar(
    FlPluginRegistrar* registrar);

G_END_DECLS

#endif  // MAPLIBRE_GL_NATIVE_PLUGIN_H_
