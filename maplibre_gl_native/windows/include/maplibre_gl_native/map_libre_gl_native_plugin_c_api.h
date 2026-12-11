// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// Adapted from flutter-maplibre (packages/maplibre_native/windows), under the
// BSD 3-Clause License: https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE
//
// Flutter derives this file's name from the plugin class,
// MapLibreGlNativePluginCApi, which it splits at each capital letter.

#ifndef MAPLIBRE_GL_NATIVE_PLUGIN_C_API_H_
#define MAPLIBRE_GL_NATIVE_PLUGIN_C_API_H_

#include <flutter_plugin_registrar.h>

#ifdef FLUTTER_PLUGIN_IMPL
#define FLUTTER_PLUGIN_EXPORT __declspec(dllexport)
#else
#define FLUTTER_PLUGIN_EXPORT __declspec(dllimport)
#endif

#if defined(__cplusplus)
extern "C" {
#endif

// Registers the maplibre_gl_native Windows plugin. Dart reaches it through
// the C API in desktop/include/maplibre_gl_native/maplibre_gl_native_api.h,
// never through a channel.
FLUTTER_PLUGIN_EXPORT void MapLibreGlNativePluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar);

#if defined(__cplusplus)
}  // extern "C"
#endif

#endif  // MAPLIBRE_GL_NATIVE_PLUGIN_C_API_H_
