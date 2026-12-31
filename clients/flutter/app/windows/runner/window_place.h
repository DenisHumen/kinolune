// SPDX-License-Identifier: MPL-2.0
#ifndef RUNNER_WINDOW_PLACE_H_
#define RUNNER_WINDOW_PLACE_H_

#include <windows.h>

// BUG-702: where the first window stands. |wanted| is kept where all of it is
// in |work|, the monitor without its taskbar. A laptop of 1920x1080 at 150 %
// has just the 1280x720 the window asks for: its right edge was off the screen
// and its bottom under the taskbar. There it gets a little smaller and stands
// in the middle.
inline RECT PlaceInWork(const RECT& wanted, const RECT& work) {
  if (work.right <= work.left || work.bottom <= work.top ||
      (wanted.left >= work.left && wanted.top >= work.top &&
       wanted.right <= work.right && wanted.bottom <= work.bottom)) {
    return wanted;
  }
  const auto fit = [](LONG size, LONG from, LONG to, LONG* start, LONG* end) {
    // Some of the screen stays free, so that it is seen to be a window.
    constexpr LONG kPercent = 94;
    const LONG room = to - from;
    const LONG most = room * kPercent / 100;
    const LONG length = size < most ? size : most;
    *start = from + (room - length) / 2;
    *end = *start + length;
  };
  RECT placed = wanted;
  fit(wanted.right - wanted.left, work.left, work.right, &placed.left,
      &placed.right);
  fit(wanted.bottom - wanted.top, work.top, work.bottom, &placed.top,
      &placed.bottom);
  return placed;
}

#endif  // RUNNER_WINDOW_PLACE_H_
