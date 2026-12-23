// SPDX-License-Identifier: MPL-2.0
#include "display_window.h"

namespace {

// Without a window manager nothing is ever "full screen": the window just
// covers the monitor.
gboolean fills(GtkWindow* window, GdkWindow* gdk, const GdkRectangle& monitor) {
  const GdkWindowState state = gdk_window_get_state(gdk);
  if ((state & GDK_WINDOW_STATE_ICONIFIED) != 0) {
    return FALSE;
  }
  if ((state & GDK_WINDOW_STATE_FULLSCREEN) != 0) {
    return TRUE;
  }
  gint width = 0;
  gint height = 0;
  gtk_window_get_size(window, &width, &height);
  return (state & GDK_WINDOW_STATE_MAXIMIZED) == 0 &&
         width >= monitor.width && height >= monitor.height;
}

FlValue* describe(GtkWindow* window) {
  GdkWindow* gdk = gtk_widget_get_window(GTK_WIDGET(window));
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
  GdkMonitor* monitor =
      gdk == nullptr ? nullptr : gdk_display_get_monitor_at_window(display, gdk);
  if (monitor == nullptr) {
    return fl_value_new_null();
  }
  GdkRectangle area;
  gdk_monitor_get_geometry(monitor, &area);
  FlValue* answer = fl_value_new_map();
  fl_value_set_string_take(answer, "fullscreen",
                           fl_value_new_bool(fills(window, gdk, area)));
  fl_value_set_string_take(answer, "x", fl_value_new_int(area.x));
  fl_value_set_string_take(answer, "y", fl_value_new_int(area.y));
  for (gint i = 0; i < gdk_display_get_n_monitors(display); i++) {
    if (gdk_display_get_monitor(display, i) != monitor) {
      continue;
    }
    // GTK 3 has the connector only behind this deprecated call.
    G_GNUC_BEGIN_IGNORE_DEPRECATIONS
    g_autofree gchar* name = gdk_screen_get_monitor_plug_name(
        gtk_widget_get_screen(GTK_WIDGET(window)), i);
    G_GNUC_END_IGNORE_DEPRECATIONS
    if (name != nullptr) {
      fl_value_set_string_take(answer, "connector", fl_value_new_string(name));
    }
  }
  return answer;
}

void method_cb(FlMethodChannel*, FlMethodCall* call, gpointer user_data) {
  if (g_strcmp0(fl_method_call_get_name(call), "window") != 0) {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  g_autoptr(FlValue) answer = describe(GTK_WINDOW(user_data));
  fl_method_call_respond_success(call, answer, nullptr);
}

}  // namespace

void display_window_register(FlView* view, GtkWindow* window) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlMethodChannel* channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "app.kinolune/display", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, method_cb, window,
                                            nullptr);
  // Lives as long as the window.
  g_object_set_data_full(G_OBJECT(window), "kinolune-display-channel", channel,
                         g_object_unref);
}
