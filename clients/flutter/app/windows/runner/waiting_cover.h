// SPDX-License-Identifier: MPL-2.0
#ifndef RUNNER_WAITING_COVER_H_
#define RUNNER_WAITING_COVER_H_

#include <windows.h>

// UI-088: what the window shows until Flutter has drawn its first picture:
// the background of the app and its icon. It lies over the Flutter view: a
// hidden view does not draw, and the picture under the cover is there when
// the cover goes.
class WaitingCover {
 public:
  // Over what |parent| shows.
  explicit WaitingCover(HWND parent);
  // A window of its own over |screen|: the app starts in the TV mode, and its
  // own window comes with the picture.
  explicit WaitingCover(const RECT& screen);
  ~WaitingCover();
  WaitingCover(const WaitingCover&) = delete;
  WaitingCover& operator=(const WaitingCover&) = delete;

  // Draws now: the thread is about to be busy with the engine.
  void Draw();

  // |view| has come into the window: under the cover.
  void Over(HWND view);

  // The window has another size.
  void Fill();

 private:
  static LRESULT CALLBACK WndProc(HWND window, UINT message, WPARAM wparam,
                                  LPARAM lparam) noexcept;
  static void Paint(HWND window);

  static void Register();

  HWND parent_ = nullptr;
  HWND window_ = nullptr;
};

#endif  // RUNNER_WAITING_COVER_H_
