// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// Adapted from flutter-maplibre (packages/maplibre_native/windows), under the
// BSD 3-Clause License: https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE

#include <flutter/plugin_registrar_windows.h>

#include "include/maplibre_gl_native/map_libre_gl_native_plugin_c_api.h"
#include "maplibre_gl_native_plugin.h"

void MapLibreGlNativePluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  maplibre_gl_native::MapLibreGlNativePlugin::RegisterWithRegistrar(
      registrar,
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar));
}
