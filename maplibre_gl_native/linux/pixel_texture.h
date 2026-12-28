// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// Adapted from flutter-maplibre (packages/maplibre_native/linux), under the
// BSD 3-Clause License: https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE

#ifndef MAPLIBRE_GL_NATIVE_PIXEL_TEXTURE_H_
#define MAPLIBRE_GL_NATIVE_PIXEL_TEXTURE_H_

#include <flutter_linux/flutter_linux.h>

#include <cstddef>
#include <cstdint>
#include <memory>
#include <mutex>
#include <vector>

namespace maplibre_gl_native {

// The frames of a PixelTexture, which Dart writes and Flutter's raster thread
// reads. Flutter uploads the buffer that copy_pixels returns after the call,
// so a write never targets the buffer Flutter fetched last: three buffers
// rotate, and the one written is neither the front nor the fetched one.
struct PixelFrames {
  std::mutex mutex;
  std::vector<uint8_t> buffers[3];
  uint32_t widths[3] = {};
  uint32_t heights[3] = {};
  int front = -1;
  int fetched = -1;
};

// A CPU pixel buffer that Flutter samples as an external texture. Dart pushes
// each map frame into it as RGBA8 bytes when zero-copy textures are
// unavailable.
class PixelTexture {
 public:
  // Registers a texture with |registrar|.
  explicit PixelTexture(FlTextureRegistrar* registrar);
  // Unregisters it. Flutter keeps the frames until it lets go of the texture.
  ~PixelTexture();

  PixelTexture(const PixelTexture&) = delete;
  PixelTexture& operator=(const PixelTexture&) = delete;

  int64_t id() const { return id_; }

  // Replaces the pixels and tells Flutter that a new frame is available.
  void Update(size_t width, size_t height, const uint8_t* pixels,
              size_t stride);

 private:
  FlTextureRegistrar* registrar_;
  FlTexture* texture_ = nullptr;
  int64_t id_ = -1;
  std::shared_ptr<PixelFrames> frames_;
};

}  // namespace maplibre_gl_native

#endif  // MAPLIBRE_GL_NATIVE_PIXEL_TEXTURE_H_
