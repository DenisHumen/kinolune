#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "display_mode.h"
#include "displays.h"
#include "display_wake.h"
#include "graphics_watch.h"
#include "mini_window.h"
#include "start_again.h"
#include "system_media.h"
#include "video_window.h"
#include "waiting_cover.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  // |place|: where the copy that starts this one again was (BUG-427), or
  // nullptr. |tv|: it opens over the whole screen (`--tv`).
  FlutterWindow(const flutter::DartProject& project,
                const start_again::Place* place, bool tv);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // UI-088: the window is on the screen before there is anything to draw in
  // it, with the icon in the middle. |Ready|: the first picture is there.
  void ShowEarly();
  void Ready();
  std::unique_ptr<WaitingCover> cover_;
  std::optional<start_again::Place> place_;
  bool tv_ = false;
  bool waiting_ = true;
  // The mouse holds the window: its place is kept when it lets go.
  bool held_ = false;

  // The project to run.
  flutter::DartProject project_;

  // Started in the place of a copy that could not draw, and when.
  bool started_again_ = false;
  ULONGLONG created_ = 0;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // UI-022: arguments of a second start for Dart (`app.kinolune/links`).
  void OpenLinks(std::vector<std::string> args);
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      links_channel_;
  // Arguments Dart has not taken yet (it was not listening).
  std::vector<std::string> pending_links_;

  // DSN-031: the system "Transparency effects" switch for Dart
  // (`app.kinolune/transparency`): `get`, and `changed` when it flips.
  void CheckTransparency();
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      transparency_channel_;
  // The value Dart has last got: true when transparency effects are off.
  bool reduce_transparency_ = false;

  // PLAY-DSK-006: the system media panel and the media keys
  // (`app.kinolune/media_session`, media_session.dart): `update` and `clear`
  // from Dart, `command` back.
  void SendMediaCommand(SystemMedia::Command command, int64_t position_ms);
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      media_channel_;
  // PLAY-DSK-005: the mini window (`app.kinolune/pip`).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      pip_channel_;
  std::unique_ptr<MiniWindow> mini_window_;
  // PLAY-DSK-008: the monitor's refresh rate (`app.kinolune/display`).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      display_channel_;
  std::unique_ptr<DisplayMode> display_mode_;
  // DSN-063: which monitor the TV mode is on (`app.kinolune/displays`).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      displays_channel_;
  std::unique_ptr<Displays> displays_;

  // PLAY-DSK-003: HDR video under the window.
  std::unique_ptr<VideoWindow> video_window_;
  // PLAY-DSK-004: what a receiver takes (`app.kinolune/audio_passthrough`).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      passthrough_channel_;

  // BUG-403: the picture again when the monitors are back.
  std::unique_ptr<DisplayWake> display_wake_;

  // BUG-427: the graphics device is gone and Flutter cannot draw any more:
  // the app starts again where it was. Dart says with what
  // (`app.kinolune/graphics`, `lost`), then a card that draws is waited for.
  void OnGraphicsLost();
  void AwaitCard();
  std::unique_ptr<GraphicsWatch> graphics_watch_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      graphics_channel_;
  bool graphics_lost_ = false;

  // BUG-827: a thread of Flutter that never comes back from the graphics
  // driver. The device is not gone, no error is told, and the window stands
  // still for good. Dart sees that a frame it has built does not come to the
  // screen (`still`); a frame asked for here makes sure, and the app starts
  // again as with a lost device.
  void OnDrawingStill();
  void OnDrawingLooked();
  bool draw_asked_ = false;
  bool drawing_stuck_ = false;
  // The arguments of the next start, once Dart has answered or is late.
  bool again_ready_ = false;
  std::vector<std::string> again_args_;
  int card_looks_ = 0;
  int card_works_ = 0;

  // Made with the first playback.
  std::unique_ptr<SystemMedia> system_media_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
