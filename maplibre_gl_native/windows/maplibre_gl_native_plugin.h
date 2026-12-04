// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// Adapted from flutter-maplibre (packages/maplibre_native/windows), under the
// BSD 3-Clause License: https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE

#ifndef MAPLIBRE_GL_NATIVE_PLUGIN_H_
#define MAPLIBRE_GL_NATIVE_PLUGIN_H_

#include <d3d11_1.h>
#include <dxgi.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/texture_registrar.h>
#include <wrl/client.h>

#include <cstdint>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "desktop_plugin.h"
#include "shared_texture.h"

namespace maplibre_gl_native {

// A CPU pixel buffer that Flutter samples as an external texture. Dart pushes
// each map frame into it as RGBA8 bytes when zero-copy textures are
// unavailable.
class PixelTexture {
 public:
  explicit PixelTexture(flutter::TextureRegistrar* registrar);

  PixelTexture(const PixelTexture&) = delete;
  PixelTexture& operator=(const PixelTexture&) = delete;

  // Unregisters |texture| and destroys it once Flutter stops using it.
  static void Dispose(std::unique_ptr<PixelTexture> texture);

  int64_t id() const { return id_; }

  // Replaces the pixels and tells Flutter that a new frame is available.
  void Update(size_t width, size_t height, const uint8_t* pixels,
              size_t stride);

 private:
  const FlutterDesktopPixelBuffer* CopyPixelBuffer(size_t width, size_t height);

  flutter::TextureRegistrar* registrar_;
  std::unique_ptr<flutter::TextureVariant> texture_;
  int64_t id_ = -1;

  std::mutex mutex_;
  std::vector<uint8_t> pixels_;
  FlutterDesktopPixelBuffer buffer_{};
};

// The Windows DesktopPlugin: owns the textures, and the D3D11 device on
// Flutter's adapter that opens the library's shared textures.
class MapLibreGlNativePlugin : public flutter::Plugin, public DesktopPlugin {
 public:
  // |engine_registrar| is the engine's registrar that |registrar| wraps,
  // which identifies the engine.
  static void RegisterWithRegistrar(
      FlutterDesktopPluginRegistrarRef engine_registrar,
      flutter::PluginRegistrarWindows* registrar);

  MapLibreGlNativePlugin(FlutterDesktopPluginRegistrarRef engine_registrar,
                         flutter::PluginRegistrarWindows* registrar);

  ~MapLibreGlNativePlugin() override;

  bool ServesEngine(int64_t engine_id) const override;
  bool GetGpuId(int64_t engine_id, GpuId* id, std::string* error) override;
  int64_t CreatePixelTexture() override;
  bool UpdatePixelTexture(int64_t id, size_t width, size_t height,
                          size_t stride, const uint8_t* pixels) override;
  void DisposeTexture(int64_t id) override;

  // Returns -1 with |error| set when D3D11 can't open shared textures.
  int64_t CreateSharedTexture(int64_t engine_id, std::string* error);
  SharedTexture* FindSharedTexture(int64_t id);

 private:
  // A D3D11 device on the GPU that the engine |engine_id| renders on, or
  // null with |error| set.
  ID3D11Device1* GetD3D11(int64_t engine_id, std::string* error);

  // The registrar of this plugin's engine, which identifies the engine.
  FlutterDesktopPluginRegistrarRef registrar_;
  flutter::TextureRegistrar* textures_;
  // Flutter's adapter, taken from the engine on the first call that needs it.
  Microsoft::WRL::ComPtr<IDXGIAdapter> adapter_;
  Microsoft::WRL::ComPtr<ID3D11Device1> d3d_;
  GpuId adapter_luid_;
  std::map<int64_t, std::unique_ptr<PixelTexture>> pixel_textures_;
  std::map<int64_t, std::unique_ptr<SharedTexture>> shared_textures_;
};

}  // namespace maplibre_gl_native

#endif  // MAPLIBRE_GL_NATIVE_PLUGIN_H_
