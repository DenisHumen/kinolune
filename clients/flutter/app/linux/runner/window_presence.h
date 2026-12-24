// SPDX-License-Identifier: MPL-2.0
#ifndef RUNNER_WINDOW_PRESENCE_H_
#define RUNNER_WINDOW_PRESENCE_H_

#include <flutter_linux/flutter_linux.h>

// BUG-330: tells Flutter that the window is not on the screen under Wayland
// (minimized, on another desktop, the screen locked), as Windows, macOS and
// X11 do: `AppLifecycleState.hidden`.
void window_presence_register(FlView* view, GtkWindow* window);

#endif  // RUNNER_WINDOW_PRESENCE_H_
