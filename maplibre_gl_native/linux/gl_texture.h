// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// Adapted from flutter-maplibre (packages/maplibre_native/linux), under the
// BSD 3-Clause License: https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE

#ifndef MAPLIBRE_GL_NATIVE_GL_TEXTURE_H_
#define MAPLIBRE_GL_NATIVE_GL_TEXTURE_H_

#include <epoxy/gl.h>
#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "desktop_plugin.h"

namespace maplibre_gl_native {

// The size of the device and driver UUIDs that OpenGL and Vulkan report.
constexpr size_t kUuidSize = 16;

// The GPU that OpenGL renders Flutter's window on, read once from an EGL
// context that the plugin creates like Flutter's own: OpenGL ES on the
// window's display. The C library creates its Vulkan device on that GPU, so
// that OpenGL can import its memory. A context that cannot import it fails
// here, so the map falls back to CPU readback before it is shown.
class GlDevice {
 public:
  // Reads the IDs for |view|. Returns null and sets |error| when the window
  // has no OpenGL ES 3 or it lacks the extensions that import Vulkan memory.
  static std::unique_ptr<GlDevice> Create(FlView* view, std::string* error);

  // The device UUID that OpenGL reports, which the Vulkan device of the C
  // library matches.
  const GpuId& device_uuid() const { return device_uuid_; }

 private:
  GlDevice() = default;

  GpuId device_uuid_;
};

// OpenGL objects that can only be deleted with a context of Flutter's share
// group current, which only populate has.
struct GlGarbage {
  std::vector<GLuint> textures;
  std::vector<GLuint> memory_objects;
  std::vector<GLsync> fences;

  void Append(GlGarbage&& other);
  // Deletes everything, with a context of Flutter's share group current.
  void Delete();
};

// One ring image as Flutter's OpenGL context sees it.
struct GlSlot {
  // A duplicate of the library's file descriptor of the image's memory,
  // until populate imports it.
  int fd = -1;
  uint64_t size = 0;
  bool dedicated = true;
  // The imported memory and the texture on it, in Flutter's share group.
  GLuint memory_object = 0;
  GLuint texture = 0;
  // Signals once Flutter's draws that sampled the slot are done. Set when
  // populate moves Flutter on to another slot.
  GLsync fence = nullptr;
};

// What Flutter's raster thread reads of a GlTexture. It is shared with the
// GObject that Flutter calls, which can outlive the GlTexture.
struct GlFrames {
  std::mutex mutex;
  // The slots of the current ring, by index; a slot that has no image yet
  // has no file descriptor and no texture.
  std::vector<GlSlot> slots;
  // The number of the ring whose slots these are.
  uint32_t ring = 0;
  uint32_t width = 0;
  uint32_t height = 0;
  // The latest presented slot.
  int front = -1;
  // The slot that populate handed to Flutter last, which Flutter samples
  // until it populates again.
  int shown = -1;
  // The device UUID of the library's Vulkan device, checked against
  // Flutter's context once.
  GpuId device_uuid;
  bool checked = false;
  // Why Flutter's context cannot sample the ring, once that is known.
  std::string failure;
  // A 1x1 transparent texture that Flutter samples until the first frame is
  // presented, since Flutter logs every failed populate.
  GLuint placeholder = 0;
  // The OpenGL objects of replaced rings.
  GlGarbage garbage;
  // Whether the texture was disposed, so populate makes no new objects.
  bool disposed = false;
};

// A Flutter OpenGL texture that shows MapLibre frames without a CPU copy.
// MapLibre renders through Vulkan into a ring of images with exportable
// memory that the C library allocates. Flutter renders in EGL contexts of its
// own, which share nothing with any context the plugin could create, so
// populate, which runs with one of them current, imports each slot's memory
// there once and hands Flutter the texture of the latest presented slot to
// sample directly, without a copy.
//
// Flutter takes no fence for an external texture, so a slot stays in use
// while Flutter may sample it: while it is the front or the shown slot, and
// until a fence that populate inserts after Flutter moved on has signalled.
// Dart keeps a frame acquired until SlotInUse reports its slot free.
class GlTexture {
 public:
  // Creates a texture whose images come from the Vulkan device on |gl|'s
  // GPU.
  static std::unique_ptr<GlTexture> Create(FlTextureRegistrar* registrar,
                                           const GlDevice* gl,
                                           std::string* error);

  // Unregisters the texture. Its OpenGL objects are deleted by a later
  // populate of any texture.
  ~GlTexture();

  GlTexture(const GlTexture&) = delete;
  GlTexture& operator=(const GlTexture&) = delete;

  int64_t id() const { return id_; }

  // Has Flutter sample the frame at |slot| of the ring |ring| and marks it
  // available. A slot that the texture hasn't seen in this ring gets a
  // duplicate of |fd| to import. A new ring retires the previous one's
  // slots. The frame's GPU writes must be complete.
  bool Present(uint32_t ring, uint32_t slot, int fd, uint64_t size,
               bool dedicated, uint32_t width, uint32_t height,
               std::string* error);

  // Whether Flutter may still sample |slot| of the current ring, so that
  // MapLibre must not render into it yet.
  bool SlotInUse(uint32_t slot) const;

 private:
  explicit GlTexture(FlTextureRegistrar* registrar);

  FlTextureRegistrar* registrar_;
  FlTexture* texture_ = nullptr;
  int64_t id_ = -1;

  std::shared_ptr<GlFrames> frames_;
};

}  // namespace maplibre_gl_native

#endif  // MAPLIBRE_GL_NATIVE_GL_TEXTURE_H_
