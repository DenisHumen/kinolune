// SPDX-License-Identifier: MPL-2.0
#ifndef RUNNER_DISPLAY_MODE_H_
#define RUNNER_DISPLAY_MODE_H_

#include <windows.h>

#include <string>
#include <vector>

// PLAY-DSK-008: the refresh rate of the monitor a film fills
// (`app.kinolune/display`, pa_player's display_match.dart). Dart picks the
// rate; this only reads and sets it.
class DisplayMode {
 public:
  struct State {
    // The window covers its monitor.
    bool fullscreen = false;
    int width = 0;
    int height = 0;
    // Whole hertz, as Windows counts them: 59 is 59.94 Hz.
    int rate = 0;
    // The rates of the current resolution.
    std::vector<int> rates;
  };

  explicit DisplayMode(HWND window) : window_(window) {}
  ~DisplayMode() { Restore(); }

  DisplayMode(const DisplayMode&) = delete;
  DisplayMode& operator=(const DisplayMode&) = delete;

  bool Read(State* state) const;

  // Sets |rate| on the window's monitor. The change is temporary: Windows
  // undoes it itself when the process ends, however it ends.
  bool Set(int rate);

  // The monitor goes back to the mode of the system settings.
  void Restore();

 private:
  HWND window_;
  // The monitor whose rate was changed; empty when none was.
  std::wstring changed_;
};

#endif  // RUNNER_DISPLAY_MODE_H_
