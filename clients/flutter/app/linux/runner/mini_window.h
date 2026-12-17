// SPDX-License-Identifier: MPL-2.0
#ifndef RUNNER_MINI_WINDOW_H_
#define RUNNER_MINI_WINDOW_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// PLAY-DSK-005 on the channel `app.kinolune/pip` (pa_player, pip.dart): the
// window made small, without decorations and kept above the others while a
// film plays; the other monitors darkened while it fills one. Under Wayland a
// program may neither place its window nor keep it above: there it is small,
// and the compositor's own menu («Always on Top») does the rest.
void mini_window_register(FlView* view, GtkWindow* window);

#endif  // RUNNER_MINI_WINDOW_H_
