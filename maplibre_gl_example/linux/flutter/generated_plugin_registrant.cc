//
//  Generated file. Do not edit.
//

// clang-format off

#include "generated_plugin_registrant.h"

#include <maplibre_gl_native/map_libre_gl_native_plugin.h>
#include <url_launcher_linux/url_launcher_plugin.h>

void fl_register_plugins(FlPluginRegistry* registry) {
  g_autoptr(FlPluginRegistrar) maplibre_gl_native_registrar =
      fl_plugin_registry_get_registrar_for_plugin(registry, "MapLibreGlNativePlugin");
  map_libre_gl_native_plugin_register_with_registrar(maplibre_gl_native_registrar);
  g_autoptr(FlPluginRegistrar) url_launcher_linux_registrar =
      fl_plugin_registry_get_registrar_for_plugin(registry, "UrlLauncherPlugin");
  url_launcher_plugin_register_with_registrar(url_launcher_linux_registrar);
}
