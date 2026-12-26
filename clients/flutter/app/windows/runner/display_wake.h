// SPDX-License-Identifier: MPL-2.0
#ifndef RUNNER_DISPLAY_WAKE_H_
#define RUNNER_DISPLAY_WAKE_H_

#include <windows.h>

#include <functional>

// BUG-403: a picture drawn while the monitors are off is not kept by Windows
// (DXGI says "occluded", which counts as success), and Flutter draws nothing
// new until something changes: a window opened then stays white. This one asks
// for the picture again once there is a screen to show it on: the monitors are
// back, or the session is unlocked.
class DisplayWake {
 public:
  // A monitor is told to wake before it shows anything, so the picture is
  // asked for more than once.
  static constexpr UINT kEveryMs = 250;
  static constexpr int kTimes = 20;

  DisplayWake(HWND window, std::function<void()> redraw);
  ~DisplayWake();

  DisplayWake(const DisplayWake&) = delete;
  DisplayWake& operator=(const DisplayWake&) = delete;

  // Every message of the window. True when it was only for this class.
  bool OnMessage(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  void Begin();

  HWND window_;
  std::function<void()> redraw_;
  HPOWERNOTIFY power_ = nullptr;
  bool session_ = false;
  bool off_ = false;
  int left_ = 0;
};

#endif  // RUNNER_DISPLAY_WAKE_H_
