// SPDX-License-Identifier: MPL-2.0
#ifndef RUNNER_WINDOW_MEMORY_H_
#define RUNNER_WINDOW_MEMORY_H_

#include <windows.h>

#include <string>

#include "start_again.h"

// UI-088: the window opens where it was closed. Kept in the registry, not in
// the library: it is read before Flutter is there, so that the window is on
// the screen at once. Of this computer only, never synced.
namespace window_memory {

// Keeps where |window| is. A window over the whole screen (a film, the TV
// mode) and the small one over the others (PLAY-DSK-005) have no place of
// their own: the last one stays.
void Keep(HWND window);

// The place for a new window, all of it in sight on the monitors of today.
// False when nothing was kept.
bool Read(start_again::Place* place);

// The TV mode as Dart has it in its settings: whether the app starts in it,
// and the monitor chosen for it (Displays::Display::id; may be empty).
struct TvMode {
  bool on_start = false;
  std::string display;
};
void KeepTvMode(const TvMode& mode);
TvMode ReadTvMode();

}  // namespace window_memory

#endif  // RUNNER_WINDOW_MEMORY_H_
