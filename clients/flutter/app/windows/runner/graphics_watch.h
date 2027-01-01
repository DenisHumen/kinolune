// SPDX-License-Identifier: MPL-2.0
#ifndef RUNNER_GRAPHICS_WATCH_H_
#define RUNNER_GRAPHICS_WATCH_H_

#include <d3d11_4.h>
#include <windows.h>
#include <wrl/client.h>

// BUG-427: a new graphics driver, a reset of the card or a laptop leaving its
// dock takes the graphics device away from every program. Flutter does not
// make a new one (flutter/flutter#198615): the window stays white or still
// for good, while the sound and Dart go on. This one holds a device of its own
// on the same card and tells when it is taken away.
class GraphicsWatch {
 public:
  // |message| is posted to |window|, once, when the device is gone. |device|
  // is for the test; without it the one of the first card is made, the card
  // Flutter draws with.
  GraphicsWatch(HWND window, UINT message, ID3D11Device* device = nullptr);
  ~GraphicsWatch();

  GraphicsWatch(const GraphicsWatch&) = delete;
  GraphicsWatch& operator=(const GraphicsWatch&) = delete;

  // False without a card, or on a Windows that cannot tell.
  bool watching() const { return wait_ != nullptr; }

  // Whether a card draws now: false while a driver is being replaced.
  static bool CardWorks();

 private:
  static void CALLBACK Gone(void* context, BOOLEAN timed_out);

  HWND window_;
  UINT message_;
  Microsoft::WRL::ComPtr<ID3D11Device4> device_;
  DWORD cookie_ = 0;
  HANDLE event_ = nullptr;
  HANDLE wait_ = nullptr;
};

#endif  // RUNNER_GRAPHICS_WATCH_H_
