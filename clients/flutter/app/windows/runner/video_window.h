// SPDX-License-Identifier: MPL-2.0
#ifndef RUNNER_VIDEO_WINDOW_H_
#define RUNNER_VIDEO_WINDOW_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>

// PLAY-DSK-003: HDR video in full screen and Dolby Vision profile 5
// (`app.kinolune/video_window`, pa_player's hdr_window.dart). Flutter draws in
// 8-bit SDR, so libmpv renders into a window of its own, right below the app's
// window, and the app's window
// lets it show through where Flutter leaves its pixels transparent. The
// controls stay Flutter's, on top of the picture.
class VideoWindow {
 public:
  VideoWindow(HWND window, flutter::BinaryMessenger* messenger);
  ~VideoWindow();

  VideoWindow(const VideoWindow&) = delete;
  VideoWindow& operator=(const VideoWindow&) = delete;

  // Messages of the app's window: the video follows it, and Dart hears when a
  // monitor or its HDR switch changes (`changed`).
  void OnMessage(UINT message);

 private:
  // The app's window fills its monitor.
  bool Fullscreen() const;
  // Its monitor shows HDR now ("Use HDR" is on).
  bool Hdr() const;

  // Shows the window; the one libmpv draws into, or null.
  HWND Open();
  void Close();
  // Puts the host right below the app's window, over the same area.
  void Follow();

  HWND window_;
  // A black window over the app's area, and the picture in it. The picture
  // may be larger (zoom): the host cuts it.
  HWND host_ = nullptr;
  HWND picture_ = nullptr;
  // Where the picture is in the app's window.
  struct Place {
    int x = 0;
    int y = 0;
    int width = 0;
    int height = 0;
  } place_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_VIDEO_WINDOW_H_
