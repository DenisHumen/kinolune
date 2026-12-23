// SPDX-License-Identifier: MPL-2.0
#ifndef RUNNER_DISPLAY_WINDOW_H_
#define RUNNER_DISPLAY_WINDOW_H_

#include <flutter_linux/flutter_linux.h>

// PLAY-DSK-008: which monitor the window is on and whether it fills it
// (`app.kinolune/display`, method `window`). The refresh rate itself is
// changed in Dart: pa_player's linux_display.dart.
void display_window_register(FlView* view, GtkWindow* window);

#endif  // RUNNER_DISPLAY_WINDOW_H_
