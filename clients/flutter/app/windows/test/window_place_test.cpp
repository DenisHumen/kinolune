// SPDX-License-Identifier: MPL-2.0
//
// BUG-702: the first window is all on the screen. Not part of the app's build
// or of CI. From a "x64 Native Tools" prompt, in clients/flutter/app/windows:
//
//   cl /nologo /std:c++17 /EHsc /W4 /WX /DUNICODE /D_UNICODE /I runner ^
//     test\window_place_test.cpp user32.lib /Fe:%TEMP%\window_place_test.exe

#include <cstdio>

#include "window_place.h"

namespace {

int failed = 0;

// A window of 1280x720 at (10, 10) on a monitor of |w| x |h| at |percent|,
// with a taskbar of 48 at the bottom, whose corner is at |left|, |top|.
void Check(const char* what, LONG w, LONG h, LONG percent, bool kept,
           LONG left = 0, LONG top = 0) {
  const auto at = [&](LONG v) { return v * percent / 100; };
  const RECT work{left, top, left + w, top + h - at(48)};
  const RECT wanted{left + at(10), top + at(10), left + at(1290),
                    top + at(730)};
  const RECT r = PlaceInWork(wanted, work);
  const bool inside = r.left >= work.left && r.top >= work.top &&
                      r.right <= work.right && r.bottom <= work.bottom &&
                      r.right > r.left && r.bottom > r.top;
  const bool ok = inside && (EqualRect(&r, &wanted) != 0) == kept;
  if (!ok) ++failed;
  std::printf("%s %s: %ld,%ld %ldx%ld\n", ok ? "ok  " : "FAIL", what, r.left,
              r.top, r.right - r.left, r.bottom - r.top);
}

}  // namespace

int main() {
  Check("1920x1080 at 100 %", 1920, 1080, 100, true);
  Check("3840x2160 at 150 %", 3840, 2160, 150, true);
  Check("1920x1080 at 125 %", 1920, 1080, 125, true);
  Check("1920x1080 at 150 %", 1920, 1080, 150, false);
  Check("1366x768 at 100 %", 1366, 768, 100, false);
  Check("1366x768 at 125 %", 1366, 768, 125, false);
  Check("1024x768 at 100 %", 1024, 768, 100, false);
  Check("a monitor to the left", 1920, 1080, 150, false, -1920, 200);
  // No monitor is known: nothing is changed.
  const RECT wanted{10, 10, 1290, 730};
  const RECT r = PlaceInWork(wanted, RECT{});
  if (!EqualRect(&r, &wanted)) ++failed;
  std::printf("%d failed\n", failed);
  return failed ? 1 : 0;
}
