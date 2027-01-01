// SPDX-License-Identifier: MPL-2.0
#ifndef RUNNER_WINDOW_MEMORY_H_
#define RUNNER_WINDOW_MEMORY_H_

#include <windows.h>

#include "start_again.h"

// UI-088: the window opens where it was closed. Kept in the registry, not in
// the library: it is read before Flutter is there, so that the window is on
// the screen at once. Of this computer only, never synced.
namespace window_memory {

// Keeps where |window| is. A window over the whole screen (a film, the TV
// mode) has no place of its own: the last one stays, and |full| is noted.
// The small window over the others (PLAY-DSK-005) is not looked at.
void Keep(HWND window);

// The place for a new window, all of it in sight on the monitors of today.
// False when nothing was kept. |full|: it was closed over the whole screen.
bool Read(start_again::Place* place, bool* full);

}  // namespace window_memory

#endif  // RUNNER_WINDOW_MEMORY_H_
