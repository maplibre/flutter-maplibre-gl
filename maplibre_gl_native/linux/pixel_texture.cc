// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// Adapted from flutter-maplibre (packages/maplibre_native/linux), under the
// BSD 3-Clause License: https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE

#include "pixel_texture.h"

#include <cstring>
#include <new>

// The GObject that Flutter calls. It holds the frames as long as Flutter holds
// it, which can be past PixelTexture.
struct _MaplibreGlNativePixelTexture {
  FlPixelBufferTexture parent_instance;
  std::shared_ptr<maplibre_gl_native::PixelFrames>* frames;
};

G_DECLARE_FINAL_TYPE(MaplibreGlNativePixelTexture,
                     maplibre_gl_native_pixel_texture, MAPLIBRE_GL_NATIVE,
                     PIXEL_TEXTURE, FlPixelBufferTexture)

G_DEFINE_TYPE(MaplibreGlNativePixelTexture, maplibre_gl_native_pixel_texture,
              fl_pixel_buffer_texture_get_type())

namespace {

// Runs on the raster thread.
gboolean maplibre_gl_native_pixel_texture_copy_pixels(
    FlPixelBufferTexture* texture, const uint8_t** buffer, uint32_t* width,
    uint32_t* height, GError** error) {
  maplibre_gl_native::PixelFrames& frames =
      **MAPLIBRE_GL_NATIVE_PIXEL_TEXTURE(texture)->frames;
  std::lock_guard<std::mutex> lock(frames.mutex);
  if (frames.front < 0) {
    // A transparent pixel until the first frame, since Flutter logs every
    // failed copy.
    static const uint8_t kTransparent[4] = {0, 0, 0, 0};
    *buffer = kTransparent;
    *width = 1;
    *height = 1;
    return TRUE;
  }
  frames.fetched = frames.front;
  *buffer = frames.buffers[frames.front].data();
  *width = frames.widths[frames.front];
  *height = frames.heights[frames.front];
  return TRUE;
}

void maplibre_gl_native_pixel_texture_finalize(GObject* object) {
  delete MAPLIBRE_GL_NATIVE_PIXEL_TEXTURE(object)->frames;
  G_OBJECT_CLASS(maplibre_gl_native_pixel_texture_parent_class)
      ->finalize(object);
}

}  // namespace

static void maplibre_gl_native_pixel_texture_class_init(
    MaplibreGlNativePixelTextureClass* klass) {
  FL_PIXEL_BUFFER_TEXTURE_CLASS(klass)->copy_pixels =
      maplibre_gl_native_pixel_texture_copy_pixels;
  G_OBJECT_CLASS(klass)->finalize = maplibre_gl_native_pixel_texture_finalize;
}

static void maplibre_gl_native_pixel_texture_init(
    MaplibreGlNativePixelTexture* self) {
  self->frames = new std::shared_ptr<maplibre_gl_native::PixelFrames>();
}

namespace maplibre_gl_native {

PixelTexture::PixelTexture(FlTextureRegistrar* registrar)
    : registrar_(registrar), frames_(std::make_shared<PixelFrames>()) {
  auto* texture = MAPLIBRE_GL_NATIVE_PIXEL_TEXTURE(
      g_object_new(maplibre_gl_native_pixel_texture_get_type(), nullptr));
  *texture->frames = frames_;
  texture_ = FL_TEXTURE(texture);
  if (fl_texture_registrar_register_texture(registrar_, texture_)) {
    id_ = fl_texture_get_id(texture_);
  }
}

PixelTexture::~PixelTexture() {
  if (id_ >= 0) fl_texture_registrar_unregister_texture(registrar_, texture_);
  g_object_unref(texture_);
}

void PixelTexture::Update(size_t width, size_t height, const uint8_t* pixels,
                          size_t stride) {
  {
    std::lock_guard<std::mutex> lock(frames_->mutex);
    int back = 0;
    while (back == frames_->front || back == frames_->fetched) ++back;
    std::vector<uint8_t>& buffer = frames_->buffers[back];
    const size_t row_bytes = width * 4;
    buffer.resize(row_bytes * height);
    if (stride == row_bytes) {
      std::memcpy(buffer.data(), pixels, buffer.size());
    } else {
      for (size_t row = 0; row < height; ++row) {
        std::memcpy(buffer.data() + row * row_bytes, pixels + row * stride,
                    row_bytes);
      }
    }
    frames_->widths[back] = static_cast<uint32_t>(width);
    frames_->heights[back] = static_cast<uint32_t>(height);
    frames_->front = back;
  }
  fl_texture_registrar_mark_texture_frame_available(registrar_, texture_);
}

}  // namespace maplibre_gl_native
