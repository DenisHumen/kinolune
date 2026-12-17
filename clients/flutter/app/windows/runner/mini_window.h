// SPDX-License-Identifier: MPL-2.0
#ifndef RUNNER_MINI_WINDOW_H_
#define RUNNER_MINI_WINDOW_H_

#include <windows.h>

#include <vector>

// PLAY-DSK-005: the app's window made small and kept above the others while a
// film plays, and the other monitors darkened while it fills one
// (`app.kinolune/pip`, pa_player's pip.dart).
class MiniWindow {
 public:
  explicit MiniWindow(HWND window) : window_(window) {}
  ~MiniWindow();

  MiniWindow(const MiniWindow&) = delete;
  MiniWindow& operator=(const MiniWindow&) = delete;

  // The window gets the shape of a |width| x |height| picture.
  void Enter(int width, int height);
  void Leave();

  // Moves the window with the mouse until the button is let go.
  void Drag();

  void Dim(bool on);

 private:
  HWND window_;
  bool small_ = false;
  WINDOWPLACEMENT placement_ = {sizeof(WINDOWPLACEMENT)};
  LONG_PTR style_ = 0;
  std::vector<HWND> shades_;
};

#endif  // RUNNER_MINI_WINDOW_H_
