// SPDX-License-Identifier: MPL-2.0
#include "mini_window.h"

namespace {

constexpr gint kWidth = 420;
constexpr gint kMargin = 20;

struct MiniWindow {
  GtkWindow* window;
  FlMethodChannel* channel;
  gboolean small;
  gboolean maximized;
  gint x, y, width, height;
  GList* shades;
};

GdkMonitor* monitor_of(GtkWindow* window) {
  GdkWindow* gdk = gtk_widget_get_window(GTK_WIDGET(window));
  return gdk == nullptr ? nullptr
                        : gdk_display_get_monitor_at_window(
                              gtk_widget_get_display(GTK_WIDGET(window)), gdk);
}

// GNOME's title bar is a widget of ours, the others are the desktop's.
void set_decorated(GtkWindow* window, gboolean on) {
  GtkWidget* bar = gtk_window_get_titlebar(window);
  if (bar != nullptr) {
    gtk_widget_set_visible(bar, on);
  } else {
    gtk_window_set_decorated(window, on);
  }
}

void enter(MiniWindow* self, gint64 width, gint64 height) {
  if (self->small) {
    return;
  }
  self->small = TRUE;
  // The desktop itself may have it on the full screen (its own key, a
  // tiling one's rule).
  gtk_window_unfullscreen(self->window);
  self->maximized = gtk_window_is_maximized(self->window);
  if (self->maximized) {
    gtk_window_unmaximize(self->window);
  }
  gtk_window_get_position(self->window, &self->x, &self->y);
  gtk_window_get_size(self->window, &self->width, &self->height);
  set_decorated(self->window, FALSE);

  const double aspect = width > 0 && height > 0
                            ? static_cast<double>(width) / height
                            : 16.0 / 9;
  const gint w = aspect >= 1 ? kWidth : static_cast<gint>(kWidth * aspect);
  const gint h = static_cast<gint>(w / aspect);
  gtk_window_resize(self->window, w, h);
  gtk_window_set_keep_above(self->window, TRUE);
  gtk_window_stick(self->window);
  GdkMonitor* monitor = monitor_of(self->window);
  if (monitor != nullptr) {
    GdkRectangle area;
    gdk_monitor_get_workarea(monitor, &area);
    gtk_window_move(self->window, area.x + area.width - w - kMargin,
                    area.y + area.height - h - kMargin);
  }
}

void leave(MiniWindow* self) {
  if (!self->small) {
    return;
  }
  self->small = FALSE;
  gtk_window_unstick(self->window);
  gtk_window_set_keep_above(self->window, FALSE);
  set_decorated(self->window, TRUE);
  gtk_window_resize(self->window, self->width, self->height);
  gtk_window_move(self->window, self->x, self->y);
  if (self->maximized) {
    gtk_window_maximize(self->window);
  }
  gtk_window_present(self->window);
}

void pointer_position(MiniWindow* self, gint* x, gint* y) {
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(self->window));
  GdkDevice* pointer =
      gdk_seat_get_pointer(gdk_display_get_default_seat(display));
  gdk_device_get_position(pointer, nullptr, x, y);
}

void drag(MiniWindow* self) {
  gint x = 0;
  gint y = 0;
  pointer_position(self, &x, &y);
  gtk_window_begin_move_drag(self->window, GDK_BUTTON_PRIMARY, x, y,
                             gtk_get_current_event_time());
}

// With the title bar the desktop's frame is gone too (KDE, sway): the player
// draws thin edges and the desktop sizes the window from them.
void resize(MiniWindow* self, gint64 edge) {
  if (edge < GDK_WINDOW_EDGE_NORTH_WEST || edge > GDK_WINDOW_EDGE_SOUTH_EAST) {
    return;
  }
  gint x = 0;
  gint y = 0;
  pointer_position(self, &x, &y);
  gtk_window_begin_resize_drag(self->window, static_cast<GdkWindowEdge>(edge),
                               GDK_BUTTON_PRIMARY, x, y,
                               gtk_get_current_event_time());
}

gboolean draw_shade(GtkWidget*, cairo_t* cr, gpointer) {
  cairo_set_source_rgba(cr, 0, 0, 0, 0.85);
  cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
  cairo_paint(cr);
  return TRUE;
}

void dim(MiniWindow* self, gboolean on) {
  g_list_free_full(self->shades, [](gpointer shade) {
    gtk_widget_destroy(GTK_WIDGET(shade));
  });
  self->shades = nullptr;
  if (!on) {
    return;
  }
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(self->window));
  GdkScreen* screen = gtk_widget_get_screen(GTK_WIDGET(self->window));
  GdkMonitor* current = monitor_of(self->window);
  for (gint i = 0; i < gdk_display_get_n_monitors(display); i++) {
    if (gdk_display_get_monitor(display, i) == current) {
      continue;
    }
    GtkWidget* shade = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    GtkWindow* window = GTK_WINDOW(shade);
    gtk_window_set_title(window, "Kinolune");
    gtk_window_set_decorated(window, FALSE);
    gtk_window_set_accept_focus(window, FALSE);
    gtk_window_set_focus_on_map(window, FALSE);
    gtk_window_set_skip_taskbar_hint(window, TRUE);
    gtk_window_set_skip_pager_hint(window, TRUE);
    GdkVisual* visual = gdk_screen_get_rgba_visual(screen);
    if (visual != nullptr) {
      gtk_widget_set_visual(shade, visual);
    }
    gtk_widget_set_app_paintable(shade, TRUE);
    g_signal_connect(shade, "draw", G_CALLBACK(draw_shade), nullptr);
    gtk_window_fullscreen_on_monitor(window, screen, i);
    gtk_widget_show(shade);
    // What is under it can still be used.
    cairo_region_t* nothing = cairo_region_create();
    gtk_widget_input_shape_combine_region(shade, nothing);
    cairo_region_destroy(nothing);
    self->shades = g_list_prepend(self->shades, shade);
  }
  gtk_window_present(self->window);
}

gint64 integer(FlValue* args, const gchar* key) {
  FlValue* value = args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
                       ? fl_value_lookup_string(args, key)
                       : nullptr;
  return value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_INT
             ? fl_value_get_int(value)
             : 0;
}

gboolean flag(FlValue* args, const gchar* key) {
  FlValue* value = args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
                       ? fl_value_lookup_string(args, key)
                       : nullptr;
  return value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_BOOL &&
         fl_value_get_bool(value);
}

void method_cb(FlMethodChannel*, FlMethodCall* call, gpointer user_data) {
  MiniWindow* self = static_cast<MiniWindow*>(user_data);
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  g_autoptr(FlValue) yes = fl_value_new_bool(TRUE);
  FlValue* answer = nullptr;
  if (g_strcmp0(method, "isSupported") == 0) {
    answer = yes;
  } else if (g_strcmp0(method, "enter") == 0) {
    enter(self, integer(args, "width"), integer(args, "height"));
    answer = yes;
  } else if (g_strcmp0(method, "leave") == 0) {
    leave(self);
  } else if (g_strcmp0(method, "drag") == 0) {
    drag(self);
  } else if (g_strcmp0(method, "resize") == 0) {
    resize(self, integer(args, "edge"));
  } else if (g_strcmp0(method, "dim") == 0) {
    dim(self, flag(args, "on"));
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  fl_method_call_respond_success(call, answer, nullptr);
}

void destroy(gpointer data) {
  MiniWindow* self = static_cast<MiniWindow*>(data);
  dim(self, FALSE);
  g_free(self);
}

}  // namespace

void mini_window_register(FlView* view, GtkWindow* window) {
  MiniWindow* self = g_new0(MiniWindow, 1);
  self->window = window;
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "app.kinolune/pip", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, method_cb, self,
                                            nullptr);
  // Both live as long as the window.
  g_object_set_data_full(G_OBJECT(window), "kinolune-pip-channel",
                         self->channel, g_object_unref);
  g_object_set_data_full(G_OBJECT(window), "kinolune-mini-window", self,
                         destroy);
}
