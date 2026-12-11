// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// Adapted from flutter-maplibre (packages/maplibre_native/linux), under the
// BSD 3-Clause License: https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>
#include <maplibre_gl_native/maplibre_gl_native_api.h>

#include <map>
#include <memory>
#include <string>

#include "desktop_plugin.h"
#include "gl_texture.h"
#include "include/maplibre_gl_native/map_libre_gl_native_plugin.h"
#include "pixel_texture.h"

namespace maplibre_gl_native {

namespace {

// Whether the caller runs the GTK main loop, the only thread that may use GDK
// OpenGL contexts. Dart calls the plugin on its UI thread, which is this one
// when Flutter merges the UI and platform threads.
bool OnMainThread() {
  return g_main_context_is_owner(g_main_context_default());
}

}  // namespace

// The Linux DesktopPlugin: owns the textures and the IDs of the GPU that
// OpenGL renders Flutter's window on.
class LinuxPlugin : public DesktopPlugin {
 public:
  explicit LinuxPlugin(FlPluginRegistrar* registrar)
      : textures_(FL_TEXTURE_REGISTRAR(g_object_ref(
            fl_plugin_registrar_get_texture_registrar(registrar)))),
        view_(fl_plugin_registrar_get_view(registrar)) {
    if (view_ != nullptr) {
      g_object_add_weak_pointer(G_OBJECT(view_),
                                reinterpret_cast<gpointer*>(&view_));
    }
    Register();
  }

  ~LinuxPlugin() override {
    auto lock = Lock();
    Unregister();
    pixel_textures_.clear();
    gpu_textures_.clear();
    gl_.reset();
    if (view_ != nullptr) {
      g_object_remove_weak_pointer(G_OBJECT(view_),
                                   reinterpret_cast<gpointer*>(&view_));
    }
    g_object_unref(textures_);
  }

  bool ServesEngine(int64_t engine_id) const override {
    // The engine id is the FlEngine of the calling isolate, which is alive
    // while that isolate runs. A plugin of an engine that is gone keeps its
    // registrar referenced, so no other engine has that registrar.
    return fl_engine_get_texture_registrar(reinterpret_cast<FlEngine*>(
               static_cast<intptr_t>(engine_id))) == textures_;
  }

  bool GetGpuId(int64_t /*engine_id*/, GpuId* id, std::string* error) override {
    // OpenGL names the GPU that Flutter renders on, which the C library
    // creates its Vulkan device on.
    EnsureGl();
    if (!gl_) {
      *error = gl_error_;
      return false;
    }
    *id = gl_->device_uuid();
    return true;
  }

  int64_t CreatePixelTexture() override {
    auto texture = std::make_unique<PixelTexture>(textures_);
    const int64_t id = texture->id();
    if (id >= 0) pixel_textures_.emplace(id, std::move(texture));
    return id;
  }

  bool UpdatePixelTexture(int64_t id, size_t width, size_t height,
                          size_t stride, const uint8_t* pixels) override {
    const auto texture = pixel_textures_.find(id);
    if (texture == pixel_textures_.end()) return false;
    texture->second->Update(width, height, pixels, stride);
    return true;
  }

  // Returns null with |error| set when Flutter's OpenGL cannot import the
  // library's images, and Dart falls back to a pixel buffer texture.
  GlTexture* CreateGpuTexture(std::string* error) {
    // The GPU IDs are read on the main thread once; the textures need no
    // OpenGL context of their own, as populate imports their memory into
    // Flutter's.
    EnsureGl();
    if (!gl_) {
      *error = gl_error_;
      return nullptr;
    }
    auto texture = GlTexture::Create(textures_, gl_.get(), error);
    if (!texture) return nullptr;
    GlTexture* raw = texture.get();
    gpu_textures_.emplace(raw->id(), std::move(texture));
    return raw;
  }

  GlTexture* FindGpuTexture(int64_t id) {
    const auto texture = gpu_textures_.find(id);
    return texture == gpu_textures_.end() ? nullptr : texture->second.get();
  }

  void DisposeTexture(int64_t id) override {
    if (gpu_textures_.erase(id) == 0) pixel_textures_.erase(id);
  }

 private:
  // Reads the GPU IDs once, on the main thread.
  void EnsureGl() {
    if (gl_tried_ || !OnMainThread()) return;
    gl_tried_ = true;
    gl_ = GlDevice::Create(view_, &gl_error_);
  }

  FlTextureRegistrar* textures_;
  // Cleared when Flutter destroys the view.
  FlView* view_;
  std::unique_ptr<GlDevice> gl_;
  bool gl_tried_ = false;
  std::string gl_error_ =
      "The GPU is only queried on the GTK main thread, and Dart did not call "
      "the plugin there first.";
  std::map<int64_t, std::unique_ptr<PixelTexture>> pixel_textures_;
  std::map<int64_t, std::unique_ptr<GlTexture>> gpu_textures_;
};

constexpr const char* kNoTexture = "No GPU texture with this id.";

// The plugin of the engine |engine_id|, or null with |error| written; the
// caller holds the lock.
LinuxPlugin* Plugin(int64_t engine_id, char* error, size_t error_size) {
  auto* plugin = static_cast<LinuxPlugin*>(DesktopPlugin::ForEngine(engine_id));
  if (plugin == nullptr) {
    WriteError("The maplibre_gl_native plugin is not registered.", error,
               error_size);
  }
  return plugin;
}

// Finds a GPU texture of the engine |engine_id|; the caller holds the lock.
GlTexture* FindGpuTexture(int64_t engine_id, int64_t texture_id, char* error,
                          size_t error_size) {
  LinuxPlugin* plugin = Plugin(engine_id, error, error_size);
  GlTexture* texture =
      plugin == nullptr ? nullptr : plugin->FindGpuTexture(texture_id);
  if (plugin != nullptr && texture == nullptr) {
    WriteError(kNoTexture, error, error_size);
  }
  return texture;
}

// $XDG_DATA_HOME/<application id>/mbgl-offline.db, after its directory was
// created, or an empty string.
std::string CreateDatabasePath() {
  const char* name = nullptr;
  if (GApplication* application = g_application_get_default()) {
    name = g_application_get_application_id(application);
  }
  if (name == nullptr || name[0] == '\0') name = g_get_prgname();
  if (name == nullptr || name[0] == '\0') return {};
  g_autofree gchar* directory =
      g_build_filename(g_get_user_data_dir(), name, nullptr);
  if (g_mkdir_with_parents(directory, 0700) != 0) return {};
  g_autofree gchar* file =
      g_build_filename(directory, kDatabaseFileName, nullptr);
  return file;
}

}  // namespace maplibre_gl_native

// The functions of the C API that only Linux has, and the database path.

const char* maplibre_gl_native_database_path(void) {
  static const std::string path = maplibre_gl_native::CreateDatabasePath();
  return path.empty() ? nullptr : path.c_str();
}

using maplibre_gl_native::DesktopPlugin;
using maplibre_gl_native::GlTexture;
using maplibre_gl_native::WriteError;

int64_t maplibre_gl_native_create_gpu_texture(int64_t engine_id, char* error,
                                              size_t error_size) {
  auto lock = DesktopPlugin::Lock();
  auto* plugin = maplibre_gl_native::Plugin(engine_id, error, error_size);
  if (plugin == nullptr) return -1;
  std::string message;
  GlTexture* texture = plugin->CreateGpuTexture(&message);
  if (texture == nullptr) {
    WriteError(message, error, error_size);
    return -1;
  }
  return texture->id();
}

bool maplibre_gl_native_present_gpu_texture(int64_t engine_id,
                                            int64_t texture_id, uint32_t ring,
                                            uint32_t slot, int32_t fd,
                                            uint64_t size, bool dedicated,
                                            uint32_t width, uint32_t height,
                                            char* error, size_t error_size) {
  auto lock = DesktopPlugin::Lock();
  GlTexture* texture = maplibre_gl_native::FindGpuTexture(engine_id, texture_id,
                                                          error, error_size);
  if (texture == nullptr) return false;
  std::string message;
  if (!texture->Present(ring, slot, fd, size, dedicated, width, height,
                        &message)) {
    WriteError(message, error, error_size);
    return false;
  }
  return true;
}

bool maplibre_gl_native_gpu_texture_slot_in_use(int64_t engine_id,
                                                int64_t texture_id,
                                                uint32_t slot) {
  auto lock = DesktopPlugin::Lock();
  GlTexture* texture =
      maplibre_gl_native::FindGpuTexture(engine_id, texture_id, nullptr, 0);
  return texture != nullptr && texture->SlotInUse(slot);
}

void map_libre_gl_native_plugin_register_with_registrar(
    FlPluginRegistrar* registrar) {
  // Every engine registers a plugin of its own, which lives as long as the
  // process: render sessions on core workers may outlive the engine, and
  // Linux plugins get no shutdown call.
  new maplibre_gl_native::LinuxPlugin(registrar);
}
