// SPDX-License-Identifier: MPL-2.0
#include "video_window.h"

#ifdef GDK_WINDOWING_WAYLAND

#include <dlfcn.h>
#include <gdk/gdkwayland.h>
#include <string.h>
#include <sys/eventfd.h>
#include <sys/mman.h>
#include <unistd.h>
#include <wayland-client.h>

#include "color-management-v1-client-protocol.h"
#include "viewporter-client-protocol.h"

namespace {

// The same struct as in tools/mpv/patches/mpv/0009 (context_wayland_embed.h).
struct MpvTarget {
  uint32_t magic;
  int32_t in_use;
  void* display;
  void* surface;
  int32_t width;
  int32_t height;
  int32_t hdr;
  int32_t event_fd;
};
constexpr uint32_t kMpvTargetMagic = 0x4b574c31u;

struct VideoWindow;

// The film: its surface and black under it, so that the desktop never shows
// through before the first frame and while the size changes.
struct Film {
  VideoWindow* owner;
  MpvTarget target;
  wl_surface* video;
  wl_subsurface* video_role;
  wp_viewport* video_view;
  wl_surface* black;
  wl_subsurface* black_role;
  wp_viewport* black_view;
};

struct VideoWindow {
  FlView* view;
  GtkWindow* window;
  FlMethodChannel* channel;
  wl_display* display;
  wl_registry* registry;
  wl_subcompositor* subcompositor;
  wl_shm* shm;
  wp_viewporter* viewporter;
  wl_buffer* pixel;
  Film* film;

  // What the desktop prefers for this window.
  wp_color_manager_v1* colors;
  gboolean parametric;
  wp_color_management_surface_feedback_v1* feedback;
  wp_image_description_v1* description;
  wp_image_description_info_v1* info;
  gboolean pq;
  uint32_t max_nits;
  uint32_t white_nits;
  gboolean hdr;
};

void tell_mpv(Film* film) {
  const uint64_t one = 1;
  if (write(film->target.event_fd, &one, sizeof(one)) < 0) {
    // Full: mpv has not read the last change yet, it is told anyway.
  }
}

// ---- HDR of the monitor ----------------------------------------------------

void ask_preferred(VideoWindow* self);

void drop_description(VideoWindow* self) {
  g_clear_pointer(&self->info, wp_image_description_info_v1_destroy);
  g_clear_pointer(&self->description, wp_image_description_v1_destroy);
}

void set_hdr(VideoWindow* self, gboolean hdr) {
  if (self->hdr == hdr) {
    return;
  }
  self->hdr = hdr;
  if (self->film != nullptr) {
    __atomic_store_n(&self->film->target.hdr, hdr ? 1 : 0, __ATOMIC_RELEASE);
    tell_mpv(self->film);
  }
  fl_method_channel_invoke_method(self->channel, "changed", nullptr, nullptr,
                                  nullptr, nullptr);
}

void info_done(void* data, wp_image_description_info_v1* info) {
  VideoWindow* self = static_cast<VideoWindow*>(data);
  // `done` destroys the object on the other side; only the proxy is left.
  self->info = nullptr;
  wp_image_description_info_v1_destroy(info);
  drop_description(self);
  set_hdr(self, self->pq || self->max_nits > self->white_nits);
}

void info_icc(void*, wp_image_description_info_v1*, int32_t icc, uint32_t) {
  close(icc);
}

void info_primaries(void*, wp_image_description_info_v1*, int32_t, int32_t,
                    int32_t, int32_t, int32_t, int32_t, int32_t, int32_t) {}
void info_primaries_named(void*, wp_image_description_info_v1*, uint32_t) {}
void info_tf_power(void*, wp_image_description_info_v1*, uint32_t) {}

void info_tf_named(void* data, wp_image_description_info_v1*, uint32_t tf) {
  static_cast<VideoWindow*>(data)->pq =
      tf == WP_COLOR_MANAGER_V1_TRANSFER_FUNCTION_ST2084_PQ;
}

void info_luminances(void* data, wp_image_description_info_v1*, uint32_t,
                     uint32_t max_lum, uint32_t reference_lum) {
  VideoWindow* self = static_cast<VideoWindow*>(data);
  self->max_nits = max_lum;
  self->white_nits = reference_lum;
}

void info_target_primaries(void*, wp_image_description_info_v1*, int32_t,
                           int32_t, int32_t, int32_t, int32_t, int32_t,
                           int32_t, int32_t) {}
void info_target_luminance(void*, wp_image_description_info_v1*, uint32_t,
                           uint32_t) {}
void info_target_max_cll(void*, wp_image_description_info_v1*, uint32_t) {}
void info_target_max_fall(void*, wp_image_description_info_v1*, uint32_t) {}

const wp_image_description_info_v1_listener kInfoListener = {
    info_done,         info_icc,
    info_primaries,    info_primaries_named,
    info_tf_power,     info_tf_named,
    info_luminances,   info_target_primaries,
    info_target_luminance, info_target_max_cll,
    info_target_max_fall,
};

void description_failed(void* data, wp_image_description_v1*, uint32_t,
                        const char* message) {
  g_debug("video window: no description of the monitor: %s", message);
  drop_description(static_cast<VideoWindow*>(data));
}

void description_ready(void* data, wp_image_description_v1* description,
                       uint32_t) {
  VideoWindow* self = static_cast<VideoWindow*>(data);
  self->pq = FALSE;
  self->max_nits = 0;
  self->white_nits = 0;
  self->info = wp_image_description_v1_get_information(description);
  wp_image_description_info_v1_add_listener(self->info, &kInfoListener, self);
}

wp_image_description_v1_listener description_listener() {
  wp_image_description_v1_listener listener = {};
  listener.failed = description_failed;
  listener.ready = description_ready;
  return listener;
}
const wp_image_description_v1_listener kDescriptionListener =
    description_listener();

void ask_preferred(VideoWindow* self) {
  if (self->feedback == nullptr || !self->parametric) {
    return;
  }
  drop_description(self);
  self->description =
      wp_color_management_surface_feedback_v1_get_preferred_parametric(
          self->feedback);
  wp_image_description_v1_add_listener(self->description,
                                       &kDescriptionListener, self);
}

void preferred_changed(void* data, wp_color_management_surface_feedback_v1*,
                       uint32_t) {
  ask_preferred(static_cast<VideoWindow*>(data));
}

wp_color_management_surface_feedback_v1_listener feedback_listener() {
  wp_color_management_surface_feedback_v1_listener listener = {};
  listener.preferred_changed = preferred_changed;
  return listener;
}
const wp_color_management_surface_feedback_v1_listener kFeedbackListener =
    feedback_listener();

wl_surface* window_surface(VideoWindow* self) {
  GdkWindow* gdk = gtk_widget_get_window(GTK_WIDGET(self->window));
  return gdk == nullptr || !gdk_window_is_visible(gdk)
             ? nullptr
             : gdk_wayland_window_get_wl_surface(gdk);
}

void follow_colors(VideoWindow* self) {
  drop_description(self);
  g_clear_pointer(&self->feedback,
                  wp_color_management_surface_feedback_v1_destroy);
  wl_surface* surface = window_surface(self);
  if (self->colors == nullptr || surface == nullptr) {
    return;
  }
  self->feedback =
      wp_color_manager_v1_get_surface_feedback(self->colors, surface);
  wp_color_management_surface_feedback_v1_add_listener(
      self->feedback, &kFeedbackListener, self);
  ask_preferred(self);
}

void manager_intent(void*, wp_color_manager_v1*, uint32_t) {}
void manager_feature(void* data, wp_color_manager_v1*, uint32_t feature) {
  if (feature == WP_COLOR_MANAGER_V1_FEATURE_PARAMETRIC) {
    static_cast<VideoWindow*>(data)->parametric = TRUE;
  }
}
void manager_tf(void*, wp_color_manager_v1*, uint32_t) {}
void manager_primaries(void*, wp_color_manager_v1*, uint32_t) {}
void manager_done(void* data, wp_color_manager_v1*) {
  follow_colors(static_cast<VideoWindow*>(data));
}

const wp_color_manager_v1_listener kManagerListener = {
    manager_intent, manager_feature, manager_tf, manager_primaries,
    manager_done,
};

// ---- What the desktop has --------------------------------------------------

void global_added(void* data, wl_registry* registry, uint32_t name,
                  const char* interface, uint32_t) {
  VideoWindow* self = static_cast<VideoWindow*>(data);
  const auto bind = [&](const wl_interface* what) {
    return wl_registry_bind(registry, name, what, 1);
  };
  if (strcmp(interface, wl_subcompositor_interface.name) == 0) {
    self->subcompositor =
        static_cast<wl_subcompositor*>(bind(&wl_subcompositor_interface));
  } else if (strcmp(interface, wl_shm_interface.name) == 0) {
    self->shm = static_cast<wl_shm*>(bind(&wl_shm_interface));
  } else if (strcmp(interface, wp_viewporter_interface.name) == 0) {
    self->viewporter =
        static_cast<wp_viewporter*>(bind(&wp_viewporter_interface));
  } else if (strcmp(interface, wp_color_manager_v1_interface.name) == 0) {
    self->colors =
        static_cast<wp_color_manager_v1*>(bind(&wp_color_manager_v1_interface));
    wp_color_manager_v1_add_listener(self->colors, &kManagerListener, self);
  }
}

void global_removed(void*, wl_registry*, uint32_t) {}

const wl_registry_listener kRegistryListener = {global_added, global_removed};

// ---- The surfaces ----------------------------------------------------------

// One black pixel, stretched by the viewport.
wl_buffer* black_pixel(wl_shm* shm) {
  const int fd = memfd_create("kinolune-black", MFD_CLOEXEC);
  if (fd < 0) {
    return nullptr;
  }
  const uint32_t black = 0xff000000;
  wl_buffer* buffer = nullptr;
  if (write(fd, &black, sizeof(black)) == sizeof(black)) {
    wl_shm_pool* pool = wl_shm_create_pool(shm, fd, sizeof(black));
    buffer = wl_shm_pool_create_buffer(pool, 0, 1, 1, sizeof(black),
                                       WL_SHM_FORMAT_XRGB8888);
    wl_shm_pool_destroy(pool);
  }
  close(fd);
  return buffer;
}

// Clicks go to the Flutter window above.
void pass_input(wl_compositor* compositor, wl_surface* surface) {
  wl_region* nothing = wl_compositor_create_region(compositor);
  wl_surface_set_input_region(surface, nothing);
  wl_region_destroy(nothing);
}

void leave_window(Film* film) {
  g_clear_pointer(&film->video_role, wl_subsurface_destroy);
  g_clear_pointer(&film->black_role, wl_subsurface_destroy);
}

// Both surfaces under the window. A window that was hidden and shown again
// has a new surface.
void enter_window(Film* film) {
  leave_window(film);
  VideoWindow* self = film->owner;
  wl_surface* parent = window_surface(self);
  if (parent == nullptr) {
    return;
  }
  film->video_role = wl_subcompositor_get_subsurface(self->subcompositor,
                                                     film->video, parent);
  wl_subsurface_place_below(film->video_role, parent);
  wl_subsurface_set_desync(film->video_role);
  film->black_role = wl_subcompositor_get_subsurface(self->subcompositor,
                                                     film->black, parent);
  wl_subsurface_place_below(film->black_role, film->video);
  wl_subsurface_set_desync(film->black_role);
}

// In pixels of the Flutter view.
void place(Film* film, gint64 x, gint64 y, gint64 width, gint64 height) {
  if (width < 1 || height < 1) {
    return;
  }
  VideoWindow* self = film->owner;
  GtkWidget* view = GTK_WIDGET(self->view);
  GtkWidget* window = GTK_WIDGET(self->window);
  const gint scale = MAX(1, gtk_widget_get_scale_factor(view));
  gint left = 0;
  gint top = 0;
  gtk_widget_translate_coordinates(view, window, 0, 0, &left, &top);
  left += static_cast<gint>(x / scale);
  top += static_cast<gint>(y / scale);
  const gint w = MAX(1, static_cast<gint>(width / scale));
  const gint h = MAX(1, static_cast<gint>(height / scale));
  if (film->video_role != nullptr) {
    wl_subsurface_set_position(film->video_role, left, top);
    wl_subsurface_set_position(film->black_role, left, top);
  }
  wp_viewport_set_destination(film->black_view, w, h);
  wl_surface_commit(film->black);
  // Goes out with the next picture of mpv.
  wp_viewport_set_destination(film->video_view, w, h);
  __atomic_store_n(&film->target.width, static_cast<int32_t>(width),
                   __ATOMIC_RELEASE);
  __atomic_store_n(&film->target.height, static_cast<int32_t>(height),
                   __ATOMIC_RELEASE);
  tell_mpv(film);
  // The place takes effect when the window itself is drawn.
  gtk_widget_queue_draw(window);
}

// The window lets the film through where Flutter left its pixels transparent.
void set_see_through(VideoWindow* self, gboolean on) {
  GdkRGBA background;
  gdk_rgba_parse(&background, on ? "rgba(0,0,0,0)" : "#08080A");
  fl_view_set_background_color(self->view, &background);
  // GTK neither paints the window nor calls it opaque.
  gtk_widget_set_app_paintable(GTK_WIDGET(self->window), on);
  GdkWindow* gdk = gtk_widget_get_window(GTK_WIDGET(self->window));
  if (on && gdk != nullptr) {
    gdk_window_set_opaque_region(gdk, nullptr);
  }
  gtk_widget_queue_resize(GTK_WIDGET(self->window));
}

gboolean free_film(gpointer data) {
  Film* film = static_cast<Film*>(data);
  // libmpv leaves the surface on a thread of its own.
  if (__atomic_load_n(&film->target.in_use, __ATOMIC_ACQUIRE) != 0) {
    return G_SOURCE_CONTINUE;
  }
  wp_viewport_destroy(film->video_view);
  wp_viewport_destroy(film->black_view);
  wl_surface_destroy(film->video);
  wl_surface_destroy(film->black);
  close(film->target.event_fd);
  g_free(film);
  return G_SOURCE_REMOVE;
}

void close_film(VideoWindow* self) {
  Film* film = self->film;
  if (film == nullptr) {
    return;
  }
  self->film = nullptr;
  leave_window(film);
  set_see_through(self, FALSE);
  if (free_film(film) == G_SOURCE_CONTINUE) {
    g_timeout_add(100, free_film, film);
  }
}

// The few pieces of Vulkan that has_vulkan needs, as in vulkan_core.h: no
// headers and no library are asked of who builds the app.
struct VkApplicationInfo {
  int32_t type;
  const void* next;
  const char* app;
  uint32_t app_version;
  const char* engine;
  uint32_t engine_version;
  uint32_t api_version;
};
struct VkInstanceCreateInfo {
  int32_t type;
  const void* next;
  uint32_t flags;
  const VkApplicationInfo* app;
  uint32_t layer_count;
  const char* const* layers;
  uint32_t extension_count;
  const char* const* extensions;
};
union VkPhysicalDeviceProperties {
  struct {
    uint32_t api_version, driver_version, vendor, device, type;
  } head;
  char whole[2048];  // 824 bytes on 64-bit systems.
};
constexpr uint32_t kVulkan12 = (1u << 22) | (2u << 12);
constexpr uint32_t kDeviceTypeCpu = 4;

// A graphics card that libmpv will take. Asked here, before the film leaves
// the texture. PA_VULKAN_SOFTWARE=1 also takes Mesa's renderer on the
// processor: for live checks on a server (tools/qa/linux).
gboolean find_vulkan() {
  void* vulkan = dlopen("libvulkan.so.1", RTLD_LAZY | RTLD_LOCAL);
  if (vulkan == nullptr) {
    return FALSE;
  }
  using Create = int32_t (*)(const VkInstanceCreateInfo*, const void*, void**);
  using Destroy = void (*)(void*, const void*);
  using List = int32_t (*)(void*, uint32_t*, void**);
  using Read = void (*)(void*, VkPhysicalDeviceProperties*);
  const auto create =
      reinterpret_cast<Create>(dlsym(vulkan, "vkCreateInstance"));
  const auto destroy =
      reinterpret_cast<Destroy>(dlsym(vulkan, "vkDestroyInstance"));
  const auto list =
      reinterpret_cast<List>(dlsym(vulkan, "vkEnumeratePhysicalDevices"));
  const auto read =
      reinterpret_cast<Read>(dlsym(vulkan, "vkGetPhysicalDeviceProperties"));
  if (create == nullptr || destroy == nullptr || list == nullptr ||
      read == nullptr) {
    return FALSE;
  }
  const char* extensions[] = {"VK_KHR_surface", "VK_KHR_wayland_surface"};
  VkApplicationInfo app = {};
  app.api_version = kVulkan12;
  VkInstanceCreateInfo info = {};
  info.type = 1;  // VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO
  info.app = &app;
  info.extension_count = G_N_ELEMENTS(extensions);
  info.extensions = extensions;
  void* instance = nullptr;
  if (create(&info, nullptr, &instance) != 0) {
    return FALSE;
  }
  const gboolean software =
      g_strcmp0(g_getenv("PA_VULKAN_SOFTWARE"), "1") == 0;
  void* devices[16];
  uint32_t count = G_N_ELEMENTS(devices);
  // VK_INCOMPLETE is positive: more cards than that.
  gboolean found = FALSE;
  if (list(instance, &count, devices) >= 0) {
    for (uint32_t i = 0; i < count && !found; i++) {
      VkPhysicalDeviceProperties device = {};
      read(devices[i], &device);
      found = device.head.api_version >= kVulkan12 &&
              (software || device.head.type != kDeviceTypeCpu);
    }
  }
  destroy(instance, nullptr);
  return found;
}

gboolean has_vulkan() {
  static const gboolean found = find_vulkan();
  return found;
}

gint64 open_film(VideoWindow* self) {
  close_film(self);
  if (self->subcompositor == nullptr || self->shm == nullptr ||
      self->viewporter == nullptr || window_surface(self) == nullptr ||
      !has_vulkan()) {
    return 0;
  }
  if (self->pixel == nullptr) {
    self->pixel = black_pixel(self->shm);
  }
  const int event_fd = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
  if (self->pixel == nullptr || event_fd < 0) {
    if (event_fd >= 0) {
      close(event_fd);
    }
    return 0;
  }
  wl_compositor* compositor = gdk_wayland_display_get_wl_compositor(
      gtk_widget_get_display(GTK_WIDGET(self->window)));
  Film* film = g_new0(Film, 1);
  film->owner = self;
  film->video = wl_compositor_create_surface(compositor);
  film->black = wl_compositor_create_surface(compositor);
  film->video_view =
      wp_viewporter_get_viewport(self->viewporter, film->video);
  film->black_view =
      wp_viewporter_get_viewport(self->viewporter, film->black);
  pass_input(compositor, film->video);
  pass_input(compositor, film->black);
  wl_surface_attach(film->black, self->pixel, 0, 0);
  film->target.magic = kMpvTargetMagic;
  film->target.display = self->display;
  film->target.surface = film->video;
  film->target.hdr = self->hdr ? 1 : 0;
  film->target.event_fd = event_fd;
  self->film = film;
  enter_window(film);
  // The whole view until Flutter says where the picture is.
  GtkWidget* view = GTK_WIDGET(self->view);
  const gint scale = gtk_widget_get_scale_factor(view);
  place(film, 0, 0, gtk_widget_get_allocated_width(view) * scale,
        gtk_widget_get_allocated_height(view) * scale);
  set_see_through(self, TRUE);
  return static_cast<gint64>(reinterpret_cast<intptr_t>(&film->target));
}

// ---- The channel and the window --------------------------------------------

gint64 number(FlValue* args, const gchar* key) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    return 0;
  }
  FlValue* value = fl_value_lookup_string(args, key);
  return value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_INT
             ? fl_value_get_int(value)
             : 0;
}

void method_cb(FlMethodChannel*, FlMethodCall* call, gpointer user_data) {
  VideoWindow* self = static_cast<VideoWindow*>(user_data);
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  g_autoptr(FlValue) answer = nullptr;
  if (g_strcmp0(method, "hdr") == 0) {
    answer = fl_value_new_bool(self->hdr);
  } else if (g_strcmp0(method, "open") == 0) {
    answer = fl_value_new_int(open_film(self));
  } else if (g_strcmp0(method, "place") == 0) {
    if (self->film != nullptr) {
      place(self->film, number(args, "x"), number(args, "y"),
            number(args, "width"), number(args, "height"));
    }
  } else if (g_strcmp0(method, "close") == 0) {
    // The one that is meant: another film may be open by now.
    if (self->film != nullptr &&
        number(args, "handle") == static_cast<gint64>(reinterpret_cast<intptr_t>(
                                      &self->film->target))) {
      close_film(self);
    }
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  fl_method_call_respond_success(call, answer, nullptr);
}

void map_cb(GtkWidget*, gpointer user_data) {
  VideoWindow* self = static_cast<VideoWindow*>(user_data);
  follow_colors(self);
  if (self->film != nullptr) {
    enter_window(self->film);
    fl_method_channel_invoke_method(self->channel, "changed", nullptr, nullptr,
                                    nullptr, nullptr);
  }
}

// The surface of the window goes: first what hangs on it.
void unmap_cb(GtkWidget*, gpointer user_data) {
  VideoWindow* self = static_cast<VideoWindow*>(user_data);
  drop_description(self);
  g_clear_pointer(&self->feedback,
                  wp_color_management_surface_feedback_v1_destroy);
  if (self->film != nullptr) {
    leave_window(self->film);
  }
}

// GTK calls the window opaque again with every new size.
void size_cb(GtkWidget* window, GdkRectangle*, gpointer user_data) {
  GdkWindow* gdk = gtk_widget_get_window(window);
  if (static_cast<VideoWindow*>(user_data)->film != nullptr && gdk != nullptr) {
    gdk_window_set_opaque_region(gdk, nullptr);
  }
}

}  // namespace

#endif  // GDK_WINDOWING_WAYLAND

void video_window_register(FlView* view, GtkWindow* window) {
#ifdef GDK_WINDOWING_WAYLAND
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
  if (!GDK_IS_WAYLAND_DISPLAY(display)) {
    return;
  }
  // Lives as long as the app, like its only window.
  VideoWindow* self = g_new0(VideoWindow, 1);
  self->view = view;
  self->window = window;
  self->display = gdk_wayland_display_get_wl_display(display);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "app.kinolune/video_window", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, method_cb, self,
                                            nullptr);
  self->registry = wl_display_get_registry(self->display);
  wl_registry_add_listener(self->registry, &kRegistryListener, self);
  g_signal_connect_after(window, "map", G_CALLBACK(map_cb), self);
  g_signal_connect(window, "unmap", G_CALLBACK(unmap_cb), self);
  g_signal_connect_after(window, "size-allocate", G_CALLBACK(size_cb), self);
#endif
}
