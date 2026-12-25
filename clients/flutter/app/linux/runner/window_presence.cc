// SPDX-License-Identifier: MPL-2.0
#include "window_presence.h"

#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif

#include <string.h>

// Wayland does not tell GTK 3 that a window was minimized: Flutter only sees
// it lose the keyboard, as when the user clicks another window. Two signs are
// left:
// - the desktop suspends the window (GNOME, Plasma 6 with a new GTK 3): GTK
//   says that the window is fully obscured;
// - the compositor stops asking a window nobody can see for frames (Plasma 5
//   says nothing else). So while the window has no focus one frame is asked
//   for every second, and when none comes for a few seconds the window is off
//   the screen.
// A window with others over it keeps its frames in Plasma. GNOME treats one
// that is covered completely as unseen, as macOS does.

namespace {

constexpr guint kProbeSeconds = 1;
constexpr guint kMissedProbes = 3;

struct WindowPresence {
  GtkWindow* window;
  FlBinaryMessenger* messenger;
  guint timer;
  guint tick;
  guint missed;
  gboolean focused;
  gboolean obscured;
  gboolean hidden;
};

void send_state(WindowPresence* self, const gchar* state) {
  g_debug("window presence: %s", state);
  g_autoptr(GBytes) message = g_bytes_new(state, strlen(state));
  fl_binary_messenger_send_on_channel(self->messenger, "flutter/lifecycle",
                                      message, nullptr, nullptr, nullptr);
}

gboolean probe_cb(gpointer user_data);

// Probes run only while the window may have left the screen unnoticed.
void update_probing(WindowPresence* self) {
  self->missed = 0;
  if (self->focused || self->obscured || self->hidden) {
    g_clear_handle_id(&self->timer, g_source_remove);
  } else if (self->timer == 0) {
    self->timer = g_timeout_add_seconds(kProbeSeconds, probe_cb, self);
  }
}

void set_hidden(WindowPresence* self, gboolean hidden) {
  if (self->hidden != hidden) {
    self->hidden = hidden;
    send_state(self, hidden          ? "AppLifecycleState.hidden"
                     : self->focused ? "AppLifecycleState.resumed"
                                     : "AppLifecycleState.inactive");
  }
  update_probing(self);
}

// The compositor asked for a frame: the window is on the screen.
gboolean tick_cb(GtkWidget* widget, GdkFrameClock* clock, gpointer user_data) {
  WindowPresence* self = static_cast<WindowPresence*>(user_data);
  self->tick = 0;
  self->missed = 0;
  if (!self->obscured) {
    set_hidden(self, FALSE);
  }
  return G_SOURCE_REMOVE;
}

gboolean probe_cb(gpointer user_data) {
  WindowPresence* self = static_cast<WindowPresence*>(user_data);
  if (self->tick == 0) {
    self->tick = gtk_widget_add_tick_callback(GTK_WIDGET(self->window),
                                              tick_cb, self, nullptr);
    return G_SOURCE_CONTINUE;
  }
  if (++self->missed < kMissedProbes) {
    return G_SOURCE_CONTINUE;
  }
  // The frame asked for stays asked: it comes when the window is back.
  self->timer = 0;
  set_hidden(self, TRUE);
  return G_SOURCE_REMOVE;
}

gboolean state_cb(GtkWidget* window, GdkEventWindowState* event,
                  gpointer user_data) {
  WindowPresence* self = static_cast<WindowPresence*>(user_data);
  const gboolean focused =
      (event->new_window_state & GDK_WINDOW_STATE_FOCUSED) != 0;
  if (focused != self->focused) {
    self->focused = focused;
    if (focused && !self->obscured) {
      set_hidden(self, FALSE);
    } else {
      update_probing(self);
    }
  }
  return GDK_EVENT_PROPAGATE;
}

gboolean visibility_cb(GtkWidget* window, GdkEventVisibility* event,
                       gpointer user_data) {
  WindowPresence* self = static_cast<WindowPresence*>(user_data);
  self->obscured = event->state == GDK_VISIBILITY_FULLY_OBSCURED;
  set_hidden(self, self->obscured);
  return GDK_EVENT_PROPAGATE;
}

void destroy_cb(GtkWidget* window, gpointer user_data) {
  WindowPresence* self = static_cast<WindowPresence*>(user_data);
  g_clear_handle_id(&self->timer, g_source_remove);
  if (self->tick != 0) {
    gtk_widget_remove_tick_callback(window, self->tick);
  }
  g_signal_handlers_disconnect_by_data(window, self);
  g_object_unref(self->messenger);
  g_free(self);
}

}  // namespace

void window_presence_register(FlView* view, GtkWindow* window) {
#ifdef GDK_WINDOWING_WAYLAND
  GtkWidget* widget = GTK_WIDGET(window);
  if (!GDK_IS_WAYLAND_DISPLAY(gtk_widget_get_display(widget))) {
    return;
  }
  WindowPresence* self = g_new0(WindowPresence, 1);
  self->window = window;
  self->messenger = FL_BINARY_MESSENGER(g_object_ref(
      fl_engine_get_binary_messenger(fl_view_get_engine(view))));
  gtk_widget_add_events(widget, GDK_VISIBILITY_NOTIFY_MASK);
  g_signal_connect(widget, "window-state-event", G_CALLBACK(state_cb), self);
  g_signal_connect(widget, "visibility-notify-event",
                   G_CALLBACK(visibility_cb), self);
  g_signal_connect(widget, "destroy", G_CALLBACK(destroy_cb), self);
#endif
}
