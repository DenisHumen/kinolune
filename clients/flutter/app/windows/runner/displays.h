// SPDX-License-Identifier: MPL-2.0
#ifndef RUNNER_DISPLAYS_H_
#define RUNNER_DISPLAYS_H_

#include <windows.h>

#include <string>
#include <vector>

// DSN-063: the monitors of the computer, by the names people know, and the
// window on the one the TV mode is shown on (`app.kinolune/displays`).
class Displays {
 public:
  struct Display {
    // The path of the monitor itself: the same after a restart and when the
    // monitors are numbered anew.
    std::string id;
    // «LG TV»; empty when the monitor has not told it.
    std::string name;
    RECT frame = {};
    bool primary = false;
    // The window is on it.
    bool current = false;
  };

  explicit Displays(HWND window) : window_(window) {}

  Displays(const Displays&) = delete;
  Displays& operator=(const Displays&) = delete;

  // From left to right, as they stand on the desk.
  std::vector<Display> List() const;

  // Moves the window to the monitor |id| and keeps where it was. False when
  // there is no such monitor.
  bool MoveTo(const std::string& id);

  // The window goes back to where MoveTo() took it from.
  void Back();

 private:
  HWND window_;
  bool moved_ = false;
  WINDOWPLACEMENT before_ = {sizeof(WINDOWPLACEMENT)};
};

#endif  // RUNNER_DISPLAYS_H_
