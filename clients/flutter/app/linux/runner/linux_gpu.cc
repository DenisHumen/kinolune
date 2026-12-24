// SPDX-License-Identifier: MPL-2.0
//
// BUG-068: two Linux problems seen on the NVIDIA proprietary driver
// (RTX 4070, Ubuntu 26.04 GNOME, Wayland and X11 alike).
//
// 1. The UI filled only the bottom-left quarter of the window, the rest
//    black. Flutter 3.50's Linux embedder composites the engine's layers
//    into the window's frame with glBlitFramebuffer, except on drivers it
//    lists as having a broken blit (NVIDIA, Vivante, ARM: flutter#152099).
//    There it draws the layer as a quad with a shader, and that path puts
//    the quad at the wrong place: it sets the shader's `offset` to
//    (2x/w - 1, 2y/h - 1), which is (-1, -1) for the one window-sized layer
//    the app has, while the quad's vertices already span -1..1. The frame
//    lands at -2..0 in clip space, a quarter of it visible. Fixed upstream
//    in flutter#196083 (offset (2x/w + sx - 1, 1 - 2y/h - sy), (0, 0) for
//    a window-sized layer), which is not in 3.50.0; 3.50.4, which CI builds
//    with since BUG-283, has it (flutter#196418). Mesa (software GL) is not
//    on the list, so forcing it hid the bug.
//
//    The engine calls OpenGL through libepoxy, whose dispatch pointers are
//    public, writable variables (`epoxy_glUniform2f`). The runner wraps that
//    one pointer: when the compositor's program (uniforms `offset`, `scale`,
//    attribute `in_texcoord`) gets offset (-1, -1), it gets (0, 0). Nothing
//    else changes; an engine with the upstream fix never sends (-1, -1), so
//    the wrapper does nothing there and can go with the Flutter update.
//    KINOLUNE_GL_LAYER_FIX=0 turns it off.
//
// 2. Opening a clip aborted the whole app with "Could not create GBM EGL
//    display: EGL_NOT_INITIALIZED. Aborting...": WebKitGTK's DMA-BUF
//    renderer needs a GBM EGL display, cannot create one there and calls
//    CRASH() in our process, where nothing can catch it. WebKit's own switch
//    WEBKIT_DISABLE_DMABUF_RENDERER=1 makes it use its other renderer. The
//    runner sets it before WebKit loads when GBM is not to be trusted: the
//    NVIDIA proprietary driver, no DRM render node, or software GL forced.
//    A value the user set wins (WEBKIT_DISABLE_DMABUF_RENDERER=0 keeps the
//    DMA-BUF renderer). A web process that dies later is reported to Dart
//    (`failed`, twitch_webview.cc), which shows the error state.

#include "linux_gpu.h"

#include <dlfcn.h>
#include <glib.h>
#include <string.h>

#include <atomic>

namespace {

typedef int GLint;
typedef unsigned int GLuint;
typedef unsigned int GLenum;
typedef float GLfloat;
typedef char GLchar;
typedef unsigned char GLubyte;

constexpr GLenum kGlVendor = 0x1F00;
constexpr GLenum kGlCurrentProgram = 0x8B8D;

using Uniform2f = void (*)(GLint, GLfloat, GLfloat);
using GetIntegerv = void (*)(GLenum, GLint*);
using GetUniformLocation = GLint (*)(GLuint, const GLchar*);
using GetAttribLocation = GLint (*)(GLuint, const GLchar*);
using GetString = const GLubyte* (*)(GLenum);

// libepoxy's dispatch slots (the variables behind its gl* macros).
Uniform2f* uniform2f_slot = nullptr;
GetIntegerv* get_integerv_slot = nullptr;
GetUniformLocation* get_uniform_location_slot = nullptr;
GetAttribLocation* get_attrib_location_slot = nullptr;
GetString* get_string_slot = nullptr;

// What the slot held before the wrapper: epoxy's resolver stub. It
// resolves the driver's function only while the slot still points at the
// stub (otherwise it calls whatever is in the slot), stores it there and
// calls it.
Uniform2f uniform2f_stub = nullptr;
std::atomic<Uniform2f> uniform2f_real{nullptr};
GetString get_string_stub = nullptr;
std::atomic<GetString> get_string_real{nullptr};
const gchar* fake_vendor = nullptr;

template <typename T>
T* epoxy_slot(const char* name) {
  return reinterpret_cast<T*>(dlsym(RTLD_DEFAULT, name));
}

// TRUE when `location` is the `offset` uniform of Flutter's compositor
// shader (fl_compositor_opengl_shader.cc) in the current program.
bool is_compositor_offset(GLint location) {
  GLint program = 0;
  (*get_integerv_slot)(kGlCurrentProgram, &program);
  if (program <= 0) {
    return false;
  }
  const GLuint p = static_cast<GLuint>(program);
  return (*get_uniform_location_slot)(p, "offset") == location &&
         (*get_uniform_location_slot)(p, "scale") >= 0 &&
         (*get_attrib_location_slot)(p, "in_texcoord") >= 0;
}

void uniform2f_fixed(GLint location, GLfloat x, GLfloat y) {
  if (x == -1.0f && y == -1.0f && is_compositor_offset(location)) {
    x = 0.0f;
    y = 0.0f;
  }
  Uniform2f real = uniform2f_real.load(std::memory_order_acquire);
  if (real != nullptr) {
    real(location, x, y);
    return;
  }
  // First call: let epoxy resolve the driver's function into the slot and
  // call it, keep it, put the wrapper back.
  *uniform2f_slot = uniform2f_stub;
  uniform2f_stub(location, x, y);
  real = *uniform2f_slot;
  if (real != uniform2f_stub && real != uniform2f_fixed) {
    uniform2f_real.store(real, std::memory_order_release);
  }
  *uniform2f_slot = uniform2f_fixed;
}

// Check knob: KINOLUNE_GL_FAKE_VENDOR=NVIDIA makes any GPU (Mesa llvmpipe
// under Xvfb) take the engine's NVIDIA path, to reproduce and test (1).
const GLubyte* get_string_faked(GLenum name) {
  GetString real = get_string_real.load(std::memory_order_acquire);
  const GLubyte* value = nullptr;
  if (real != nullptr) {
    value = real(name);
  } else {
    *get_string_slot = get_string_stub;
    value = get_string_stub(name);
    real = *get_string_slot;
    if (real != get_string_stub && real != get_string_faked) {
      get_string_real.store(real, std::memory_order_release);
    }
    *get_string_slot = get_string_faked;
  }
  if (name == kGlVendor && value != nullptr) {
    return reinterpret_cast<const GLubyte*>(fake_vendor);
  }
  return value;
}

bool nvidia_driver_loaded() {
  return g_file_test("/proc/driver/nvidia/version", G_FILE_TEST_EXISTS);
}

bool has_render_node() {
  GDir* dir = g_dir_open("/dev/dri", 0, nullptr);
  if (dir == nullptr) {
    return false;
  }
  bool found = false;
  const gchar* name;
  while (!found && (name = g_dir_read_name(dir)) != nullptr) {
    found = g_str_has_prefix(name, "renderD");
  }
  g_dir_close(dir);
  return found;
}

bool software_gl_forced() {
  const gchar* software = g_getenv("LIBGL_ALWAYS_SOFTWARE");
  if (software != nullptr && software[0] != '\0' &&
      g_strcmp0(software, "0") != 0) {
    return true;
  }
  const gchar* vendors = g_getenv("__EGL_VENDOR_LIBRARY_FILENAMES");
  return vendors != nullptr && strstr(vendors, "mesa") != nullptr &&
         nvidia_driver_loaded();
}

}  // namespace

void linux_gpu_prepare_environment() {
  if (g_getenv("WEBKIT_DISABLE_DMABUF_RENDERER") != nullptr) {
    return;  // the user's choice
  }
  const char* reason = nullptr;
  if (nvidia_driver_loaded()) {
    reason = "NVIDIA driver";
  } else if (!has_render_node()) {
    reason = "no DRM render node";
  } else if (software_gl_forced()) {
    reason = "software OpenGL";
  }
  if (reason == nullptr) {
    return;
  }
  // Inherited by WebKit's web and GPU processes.
  g_setenv("WEBKIT_DISABLE_DMABUF_RENDERER", "1", FALSE);
  g_message("WebKit: DMA-BUF renderer off (%s)", reason);
}

void linux_gpu_install_compositor_fix() {
  const gchar* vendor = g_getenv("KINOLUNE_GL_FAKE_VENDOR");
  if (vendor != nullptr && vendor[0] != '\0') {
    get_string_slot = epoxy_slot<GetString>("epoxy_glGetString");
    if (get_string_slot != nullptr && *get_string_slot != nullptr) {
      fake_vendor = vendor;
      get_string_stub = *get_string_slot;
      *get_string_slot = get_string_faked;
      g_message("GL: vendor reported as \"%s\" (KINOLUNE_GL_FAKE_VENDOR)",
                vendor);
    }
  }

  if (g_strcmp0(g_getenv("KINOLUNE_GL_LAYER_FIX"), "0") == 0) {
    return;
  }
  uniform2f_slot = epoxy_slot<Uniform2f>("epoxy_glUniform2f");
  get_integerv_slot = epoxy_slot<GetIntegerv>("epoxy_glGetIntegerv");
  get_uniform_location_slot =
      epoxy_slot<GetUniformLocation>("epoxy_glGetUniformLocation");
  get_attrib_location_slot =
      epoxy_slot<GetAttribLocation>("epoxy_glGetAttribLocation");
  if (uniform2f_slot == nullptr || *uniform2f_slot == nullptr ||
      get_integerv_slot == nullptr || get_uniform_location_slot == nullptr ||
      get_attrib_location_slot == nullptr) {
    g_message("GL layer fix: libepoxy not found, left off");
    return;
  }
  uniform2f_stub = *uniform2f_slot;
  *uniform2f_slot = uniform2f_fixed;
}
