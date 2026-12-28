// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// Adapted from flutter-maplibre (packages/maplibre_native/linux), under the
// BSD 3-Clause License: https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE

#include "gl_texture.h"

#include <epoxy/egl.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif

#include <unistd.h>

#include <cstdio>
#include <cstring>
#include <thread>
#include <utility>

// The GObject that Flutter calls. It holds the frames as long as Flutter holds
// it, which can be past GlTexture.
struct _MaplibreGlNativeGlTexture {
  FlTextureGL parent_instance;
  std::shared_ptr<maplibre_gl_native::GlFrames>* frames;
};

G_DECLARE_FINAL_TYPE(MaplibreGlNativeGlTexture, maplibre_gl_native_gl_texture,
                     MAPLIBRE_GL_NATIVE, GL_TEXTURE, FlTextureGL)

G_DEFINE_TYPE(MaplibreGlNativeGlTexture, maplibre_gl_native_gl_texture,
              fl_texture_gl_get_type())

namespace maplibre_gl_native {

namespace {

// Populate waits for a fence that Flutter's previous frame signals, so that
// at most one slot waits for its fence at a time and MapLibre always has a
// slot to render into. Such a fence is a frame old and has practically always
// signalled, and nothing but a later populate could poll it again.
constexpr GLuint64 kFenceWaitNs = GL_TIMEOUT_IGNORED;

std::string GlError(const char* what, GLenum error) {
  char buffer[64];
  snprintf(buffer, sizeof(buffer), " failed with OpenGL error 0x%04x.",
           static_cast<unsigned>(error));
  return std::string(what) + buffer;
}

// Clears the OpenGL errors of earlier calls.
void ClearGlErrors() {
  for (int i = 0; i < 16 && glGetError() != GL_NO_ERROR; ++i) {
  }
}

// The OpenGL objects of disposed textures, which no populate of their own
// deletes anymore. Any later populate does, as every texture's objects live
// in Flutter's one share group. What the last map leaves here stays until
// the process ends.
std::mutex& OrphanMutex() {
  static std::mutex mutex;
  return mutex;
}

GlGarbage& Orphans() {
  static GlGarbage* garbage = new GlGarbage();
  return *garbage;
}

// Why the current context, which is Flutter's, cannot sample the ring, or
// an empty string when it can.
std::string CheckFlutterContext(const GlFrames& frames) {
  if (epoxy_gl_version() < 30) {
    return "Flutter's OpenGL context is older than OpenGL ES 3.0.";
  }
  if (!epoxy_has_gl_extension("GL_EXT_memory_object") ||
      !epoxy_has_gl_extension("GL_EXT_memory_object_fd")) {
    return "Flutter's OpenGL context lacks GL_EXT_memory_object_fd.";
  }
  GLint device_count = 0;
  glGetIntegerv(GL_NUM_DEVICE_UUIDS_EXT, &device_count);
  bool device_found = false;
  for (GLint i = 0; i < device_count && !device_found; ++i) {
    GLubyte uuid[GL_UUID_SIZE_EXT] = {};
    glGetUnsignedBytei_vEXT(GL_DEVICE_UUID_EXT, static_cast<GLuint>(i), uuid);
    device_found = std::memcmp(uuid, frames.device_uuid.bytes, kUuidSize) == 0;
  }
  if (!device_found) {
    return "Flutter's OpenGL context runs on another GPU than the map.";
  }
  return {};
}

// Imports |slot|'s memory into the current context, which is Flutter's, as a
// texture of |width| x |height|. Restores the texture binding, which Flutter
// may track.
bool ImportSlot(GlSlot* slot, uint32_t width, uint32_t height,
                std::string* error) {
  GLint previous_texture = 0;
  glGetIntegerv(GL_TEXTURE_BINDING_2D, &previous_texture);
  ClearGlErrors();
  glCreateMemoryObjectsEXT(1, &slot->memory_object);
  const GLint dedicated = slot->dedicated ? GL_TRUE : GL_FALSE;
  glMemoryObjectParameterivEXT(slot->memory_object,
                               GL_DEDICATED_MEMORY_OBJECT_EXT, &dedicated);
  // OpenGL owns the file descriptor once the import succeeds.
  glImportMemoryFdEXT(slot->memory_object, slot->size,
                      GL_HANDLE_TYPE_OPAQUE_FD_EXT, slot->fd);
  if (const GLenum gl_error = glGetError(); gl_error != GL_NO_ERROR) {
    close(slot->fd);
    slot->fd = -1;
    glDeleteMemoryObjectsEXT(1, &slot->memory_object);
    slot->memory_object = 0;
    *error = GlError("glImportMemoryFdEXT", gl_error);
    return false;
  }
  slot->fd = -1;
  glGenTextures(1, &slot->texture);
  glBindTexture(GL_TEXTURE_2D, slot->texture);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_TILING_EXT, GL_OPTIMAL_TILING_EXT);
  glTexStorageMem2DEXT(GL_TEXTURE_2D, 1, GL_RGBA8, static_cast<GLsizei>(width),
                       static_cast<GLsizei>(height), slot->memory_object, 0);
  // One level, so the texture is only complete without mipmap filtering.
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  glBindTexture(GL_TEXTURE_2D, static_cast<GLuint>(previous_texture));
  if (const GLenum gl_error = glGetError(); gl_error != GL_NO_ERROR) {
    *error = GlError("glTexStorageMem2DEXT", gl_error);
    return false;
  }
  return true;
}

// Moves Flutter from the shown slot to the front slot. The shown slot gets
// a fence after the draws that sampled it, and older fences are polled.
void ShowFront(GlFrames* frames) {
  const int previous = frames->shown;
  if (previous != frames->front && previous >= 0) {
    GlSlot& slot = frames->slots[previous];
    if (slot.fence != nullptr) glDeleteSync(slot.fence);
    slot.fence = glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
  }
  frames->shown = frames->front;
  for (int i = 0; i < static_cast<int>(frames->slots.size()); ++i) {
    GlSlot& slot = frames->slots[i];
    if (slot.fence == nullptr) continue;
    // The new fence is only polled, and flushed so that it signals.
    const GLuint64 timeout = i == previous ? 0 : kFenceWaitNs;
    const GLenum result =
        glClientWaitSync(slot.fence, GL_SYNC_FLUSH_COMMANDS_BIT, timeout);
    if (result != GL_TIMEOUT_EXPIRED) {
      // Signalled, or failed, which no later wait would change.
      glDeleteSync(slot.fence);
      slot.fence = nullptr;
    }
  }
}

}  // namespace

void GlGarbage::Append(GlGarbage&& other) {
  textures.insert(textures.end(), other.textures.begin(), other.textures.end());
  memory_objects.insert(memory_objects.end(), other.memory_objects.begin(),
                        other.memory_objects.end());
  fences.insert(fences.end(), other.fences.begin(), other.fences.end());
  other = GlGarbage{};
}

void GlGarbage::Delete() {
  if (!textures.empty()) {
    glDeleteTextures(static_cast<GLsizei>(textures.size()), textures.data());
  }
  if (!memory_objects.empty()) {
    glDeleteMemoryObjectsEXT(static_cast<GLsizei>(memory_objects.size()),
                             memory_objects.data());
  }
  for (GLsync fence : fences) glDeleteSync(fence);
  *this = GlGarbage{};
}

namespace {

// Moves the OpenGL objects of |slots| into |garbage| and closes the file
// descriptors that were never imported.
void Discard(std::vector<GlSlot>* slots, GlGarbage* garbage) {
  for (GlSlot& slot : *slots) {
    if (slot.fd >= 0) close(slot.fd);
    if (slot.texture != 0) garbage->textures.push_back(slot.texture);
    if (slot.memory_object != 0) {
      garbage->memory_objects.push_back(slot.memory_object);
    }
    if (slot.fence != nullptr) garbage->fences.push_back(slot.fence);
  }
  slots->clear();
}

// Runs on the raster thread, with Flutter's context current.
gboolean maplibre_gl_native_gl_texture_populate(FlTextureGL* texture,
                                                uint32_t* target,
                                                uint32_t* name, uint32_t* width,
                                                uint32_t* height,
                                                GError** error) {
  {
    std::lock_guard<std::mutex> lock(OrphanMutex());
    Orphans().Delete();
  }
  GlFrames& frames = **MAPLIBRE_GL_NATIVE_GL_TEXTURE(texture)->frames;
  std::lock_guard<std::mutex> lock(frames.mutex);
  frames.garbage.Delete();
  // Flutter reads the error whenever this returns FALSE.
  auto fail = [error](const std::string& message) {
    g_set_error_literal(error, g_quark_from_static_string("maplibre-gl-native"),
                        0, message.c_str());
    return FALSE;
  };
  if (frames.front < 0) {
    // Disposed textures get no new OpenGL objects.
    if (frames.disposed) return fail("The map texture was disposed.");
    if (frames.placeholder == 0) {
      const uint8_t transparent[4] = {0, 0, 0, 0};
      glGenTextures(1, &frames.placeholder);
      glBindTexture(GL_TEXTURE_2D, frames.placeholder);
      glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 1, 1, 0, GL_RGBA,
                   GL_UNSIGNED_BYTE, transparent);
      glBindTexture(GL_TEXTURE_2D, 0);
    }
    *target = GL_TEXTURE_2D;
    *name = frames.placeholder;
    *width = 1;
    *height = 1;
    return TRUE;
  }
  if (frames.placeholder != 0) {
    // OpenGL keeps the texture until Flutter's draws that sampled it are done.
    glDeleteTextures(1, &frames.placeholder);
    frames.placeholder = 0;
  }
  if (!frames.checked) {
    frames.checked = true;
    frames.failure = CheckFlutterContext(frames);
    if (!frames.failure.empty()) {
      g_warning("maplibre_gl_native: zero-copy textures show nothing: %s",
                frames.failure.c_str());
    }
  }
  GlSlot& slot = frames.slots[frames.front];
  if (frames.failure.empty() && slot.texture == 0 &&
      !ImportSlot(&slot, frames.width, frames.height, &frames.failure)) {
    g_warning("maplibre_gl_native: zero-copy textures show nothing: %s",
              frames.failure.c_str());
  }
  if (!frames.failure.empty()) return fail(frames.failure);
  ShowFront(&frames);
  *target = GL_TEXTURE_2D;
  *name = slot.texture;
  *width = frames.width;
  *height = frames.height;
  return TRUE;
}

void maplibre_gl_native_gl_texture_finalize(GObject* object) {
  delete MAPLIBRE_GL_NATIVE_GL_TEXTURE(object)->frames;
  G_OBJECT_CLASS(maplibre_gl_native_gl_texture_parent_class)->finalize(object);
}

}  // namespace

}  // namespace maplibre_gl_native

static void maplibre_gl_native_gl_texture_class_init(
    MaplibreGlNativeGlTextureClass* klass) {
  FL_TEXTURE_GL_CLASS(klass)->populate =
      maplibre_gl_native::maplibre_gl_native_gl_texture_populate;
  G_OBJECT_CLASS(klass)->finalize =
      maplibre_gl_native::maplibre_gl_native_gl_texture_finalize;
}

static void maplibre_gl_native_gl_texture_init(
    MaplibreGlNativeGlTexture* self) {
  self->frames = new std::shared_ptr<maplibre_gl_native::GlFrames>();
}

namespace maplibre_gl_native {

// static
std::unique_ptr<GlDevice> GlDevice::Create(FlView* view, std::string* error) {
  if (view == nullptr) {
    *error = "Flutter runs without a view.";
    return nullptr;
  }
  // Flutter's EGL display, which FlOpenGLManager gets the same way.
  GdkDisplay* gdk_display = gtk_widget_get_display(GTK_WIDGET(view));
  EGLDisplay display = EGL_NO_DISPLAY;
#ifdef GDK_WINDOWING_X11
  if (GDK_IS_X11_DISPLAY(gdk_display)) {
    display = eglGetPlatformDisplayEXT(
        EGL_PLATFORM_X11_EXT, gdk_x11_display_get_xdisplay(gdk_display),
        nullptr);
  }
#endif
#ifdef GDK_WINDOWING_WAYLAND
  if (GDK_IS_WAYLAND_DISPLAY(gdk_display)) {
    display = eglGetPlatformDisplayEXT(
        EGL_PLATFORM_WAYLAND_EXT,
        gdk_wayland_display_get_wl_display(gdk_display), nullptr);
  }
#endif
  if (display == EGL_NO_DISPLAY || !eglInitialize(display, nullptr, nullptr)) {
    *error = "The window's display has no EGL.";
    return nullptr;
  }
  // A context like Flutter's: OpenGL ES 2 requested, sharing nothing.
  const EGLint config_attributes[] = {EGL_RED_SIZE,   8, EGL_GREEN_SIZE,   8,
                                      EGL_BLUE_SIZE,  8, EGL_ALPHA_SIZE,   8,
                                      EGL_DEPTH_SIZE, 8, EGL_STENCIL_SIZE, 8,
                                      EGL_NONE};
  EGLConfig config = nullptr;
  EGLint config_count = 0;
  const EGLint context_attributes[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
  EGLContext context = EGL_NO_CONTEXT;
  if (eglBindAPI(EGL_OPENGL_ES_API) &&
      eglChooseConfig(display, config_attributes, &config, 1, &config_count) &&
      config_count > 0) {
    context =
        eglCreateContext(display, config, EGL_NO_CONTEXT, context_attributes);
  }
  if (context == EGL_NO_CONTEXT) {
    *error = "Creating an OpenGL ES context like Flutter's failed.";
    return nullptr;
  }

  // On a thread of its own, so that no context of GDK's or Flutter's is
  // current while it is.
  std::unique_ptr<GlDevice> device;
  std::thread([&] {
    GLint device_count = 0;
    if (!eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, context)) {
      char message[96];
      std::snprintf(message, sizeof(message),
                    "Making an OpenGL ES context current failed: 0x%x.",
                    eglGetError());
      *error = message;
    } else if (epoxy_gl_version() < 30) {
      *error = "OpenGL ES is older than 3.0.";
    } else if (!epoxy_has_gl_extension("GL_EXT_memory_object") ||
               !epoxy_has_gl_extension("GL_EXT_memory_object_fd")) {
      *error = "OpenGL ES lacks GL_EXT_memory_object_fd.";
    } else if (glGetIntegerv(GL_NUM_DEVICE_UUIDS_EXT, &device_count),
               device_count < 1) {
      *error = "OpenGL ES reports no device UUID.";
    } else {
      device.reset(new GlDevice());
      glGetUnsignedBytei_vEXT(GL_DEVICE_UUID_EXT, 0,
                              device->device_uuid_.bytes);
      device->device_uuid_.size = kUuidSize;
    }
    eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglReleaseThread();
  }).join();
  eglDestroyContext(display, context);
  return device;
}

// static
std::unique_ptr<GlTexture> GlTexture::Create(FlTextureRegistrar* registrar,
                                             const GlDevice* gl,
                                             std::string* error) {
  std::unique_ptr<GlTexture> texture(new GlTexture(registrar));
  texture->frames_->device_uuid = gl->device_uuid();
  auto* object = MAPLIBRE_GL_NATIVE_GL_TEXTURE(
      g_object_new(maplibre_gl_native_gl_texture_get_type(), nullptr));
  *object->frames = texture->frames_;
  texture->texture_ = FL_TEXTURE(object);
  if (!fl_texture_registrar_register_texture(registrar, texture->texture_)) {
    *error = "Flutter did not register the texture.";
    return nullptr;
  }
  texture->id_ = fl_texture_get_id(texture->texture_);
  return texture;
}

GlTexture::GlTexture(FlTextureRegistrar* registrar)
    : registrar_(registrar), frames_(std::make_shared<GlFrames>()) {}

GlTexture::~GlTexture() {
  if (texture_ != nullptr) {
    if (id_ >= 0) fl_texture_registrar_unregister_texture(registrar_, texture_);
    g_object_unref(texture_);
  }
  GlGarbage garbage;
  {
    std::lock_guard<std::mutex> lock(frames_->mutex);
    Discard(&frames_->slots, &garbage);
    garbage.Append(std::move(frames_->garbage));
    if (frames_->placeholder != 0) {
      garbage.textures.push_back(frames_->placeholder);
      frames_->placeholder = 0;
    }
    frames_->front = -1;
    frames_->shown = -1;
    frames_->disposed = true;
  }
  {
    std::lock_guard<std::mutex> lock(OrphanMutex());
    Orphans().Append(std::move(garbage));
  }
}

bool GlTexture::Present(uint32_t ring, uint32_t slot, int fd, uint64_t size,
                        bool dedicated, uint32_t width, uint32_t height,
                        std::string* error) {
  if (slot >= 64) {
    *error = "The slot does not exist.";
    return false;
  }
  {
    std::lock_guard<std::mutex> lock(frames_->mutex);
    if (ring != frames_->ring || width != frames_->width ||
        height != frames_->height) {
      // Flutter samples the old shown slot until it populates the new ring,
      // and that populate deletes the old ring's objects first. OpenGL keeps
      // the memory it imported until then, even after the library freed it.
      Discard(&frames_->slots, &frames_->garbage);
      frames_->ring = ring;
      frames_->width = width;
      frames_->height = height;
      frames_->front = -1;
      frames_->shown = -1;
    }
    if (slot >= frames_->slots.size()) frames_->slots.resize(slot + 1);
    GlSlot& gl_slot = frames_->slots[slot];
    if (gl_slot.memory_object == 0 && gl_slot.fd < 0) {
      // The library owns |fd|; populate imports, and so consumes, a copy.
      gl_slot.fd = dup(fd);
      if (gl_slot.fd < 0) {
        *error = "Duplicating the frame's file descriptor failed.";
        return false;
      }
      gl_slot.size = size;
      gl_slot.dedicated = dedicated;
    }
    frames_->front = static_cast<int>(slot);
  }
  fl_texture_registrar_mark_texture_frame_available(registrar_, texture_);
  return true;
}

bool GlTexture::SlotInUse(uint32_t slot) const {
  std::lock_guard<std::mutex> lock(frames_->mutex);
  if (slot >= frames_->slots.size()) return false;
  const int index = static_cast<int>(slot);
  return index == frames_->front || index == frames_->shown ||
         frames_->slots[slot].fence != nullptr;
}

}  // namespace maplibre_gl_native
