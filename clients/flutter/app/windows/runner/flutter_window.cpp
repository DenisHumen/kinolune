#include "flutter_window.h"

#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>

#include <optional>
#include <thread>

#include "audio_formats.h"
#include "flutter/generated_plugin_registrant.h"
#include "launch_links.h"
#include "start_again.h"
#include "window_memory.h"

namespace {

// DSN-031: Settings > Personalization > Colors > "Transparency effects".
// Off is EnableTransparency = 0; a missing value is the default (on).
bool SystemReducesTransparency() {
  DWORD value = 1;
  DWORD size = sizeof(value);
  const LSTATUS status = RegGetValueW(
      HKEY_CURRENT_USER,
      L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
      L"EnableTransparency", RRF_RT_REG_DWORD, nullptr, &value, &size);
  return status == ERROR_SUCCESS && value == 0;
}

// BUG-115: how long a closed app may take to shut down before it is ended.
constexpr DWORD kExitGraceMs = 3000;

// Ends the process if it is still here after the grace period. A shutdown
// that hangs (a sync or network call that does not return) would keep the
// library database and the single-instance mutex without a window.
void EndProcessAfterGrace() {
  std::thread([] {
    ::Sleep(kExitGraceMs);
    ::TerminateProcess(::GetCurrentProcess(), EXIT_SUCCESS);
  }).detach();
}

// UI-088: how long the cover of the TV mode stays behind the window.
constexpr UINT_PTR kCoverTimer = 0x4B4C0088;
constexpr UINT kCoverStaysMs = 500;

// PLAY-DSK-006: a command of the system media panel, from its thread.
constexpr UINT kMediaCommandMessage = WM_APP + 0x4B;

// BUG-427: the graphics device is gone, from a thread of Windows.
constexpr UINT kGraphicsLostMessage = WM_APP + 0x4C;
constexpr UINT_PTR kGraphicsTimer = 0x4B4C0427;
constexpr UINT kGraphicsTimerMs = 500;
// BUG-827: how long a frame asked for to make sure may take.
constexpr UINT_PTR kDrawTimer = 0x4B4C0827;
constexpr UINT kDrawTimerMs = 5000;
// A copy started for the same reason a moment ago is not started again.
constexpr ULONGLONG kAgainAfterMs = 5 * 60 * 1000;
// How long Dart may take to pause the film and save its place.
constexpr int kDartLooks = 6;
// A driver is replaced in a minute at most; then the app starts anyway.
constexpr int kCardLooks = 120;
// A card that is there only for a moment between two drivers does not count.
constexpr int kCardWorks = 3;

const flutter::EncodableValue* Find(const flutter::EncodableMap& map,
                                    const char* key) {
  const auto it = map.find(flutter::EncodableValue(key));
  return it == map.end() ? nullptr : &it->second;
}

std::string Text(const flutter::EncodableMap& map, const char* key) {
  const auto* value = Find(map, key);
  const auto* text = value ? std::get_if<std::string>(value) : nullptr;
  return text ? *text : std::string();
}

bool Flag(const flutter::EncodableMap& map, const char* key) {
  const auto* value = Find(map, key);
  const auto* flag = value ? std::get_if<bool>(value) : nullptr;
  return flag && *flag;
}

// Dart sends a small number as 32 bits, a large one as 64.
int64_t Integer(const flutter::EncodableMap& map, const char* key) {
  const auto* value = Find(map, key);
  return value && !value->IsNull() ? value->LongValue() : 0;
}

SystemMediaInfo MediaInfoOf(const flutter::EncodableMap& map) {
  SystemMediaInfo info;
  info.kind = Text(map, "kind");
  info.id = Text(map, "id");
  info.title = Text(map, "title");
  info.subtitle = Text(map, "subtitle");
  info.album = Text(map, "album");
  info.artwork_uri = Text(map, "artworkUri");
  info.duration_ms = Integer(map, "durationMs");
  info.position_ms = Integer(map, "positionMs");
  const auto* rate = Find(map, "rate");
  if (rate && std::holds_alternative<double>(*rate)) {
    info.rate = std::get<double>(*rate);
  }
  info.playing = Flag(map, "playing");
  info.buffering = Flag(map, "buffering");
  info.ended = Flag(map, "ended");
  info.has_next = Flag(map, "hasNext");
  info.has_previous = Flag(map, "hasPrevious");
  info.seekable = Flag(map, "seekable");
  return info;
}

// The window over the browser the person has just signed in with. Windows
// gives the foreground only to whoever was pressed last; then the window goes
// over the others without taking the keyboard, and its button on the taskbar
// blinks until somebody comes.
void ComeForward(HWND window) {
  if (::IsIconic(window)) {
    ::ShowWindow(window, SW_RESTORE);
  }
  if (::SetForegroundWindow(window) &&
      ::GetForegroundWindow() == window) {
    return;
  }
  // A small window over the others (PLAY-DSK-005) is there already.
  if ((::GetWindowLongPtr(window, GWL_EXSTYLE) & WS_EX_TOPMOST) == 0) {
    constexpr UINT kStay = SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE;
    ::SetWindowPos(window, HWND_TOPMOST, 0, 0, 0, 0, kStay);
    ::SetWindowPos(window, HWND_NOTOPMOST, 0, 0, 0, 0, kStay);
  }
  FLASHWINFO flash{};
  flash.cbSize = sizeof(flash);
  flash.hwnd = window;
  flash.dwFlags = FLASHW_TRAY | FLASHW_TIMERNOFG;
  flash.uCount = 3;
  ::FlashWindowEx(&flash);
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             const start_again::Place* place, bool tv)
    : tv_(tv),
      project_(project),
      started_again_(place != nullptr),
      created_(::GetTickCount64()) {
  if (place != nullptr) {
    place_ = *place;
  }
}

FlutterWindow::~FlutterWindow() {}

void FlutterWindow::ShowEarly() {
  start_again::Place kept;
  const bool again = place_.has_value();
  if (!again && window_memory::Read(&kept)) {
    place_ = kept;
  }
  if (place_) {
    SetShowCommand(start_again::PutTo(GetHandle(), *place_));
  }
  // In place of another copy the picture comes with the window.
  if (again) {
    return;
  }
  // The TV mode: the window would be seen to grow. The cover is over the
  // whole monitor from the start, and the window comes with the picture.
  const window_memory::TvMode tv = window_memory::ReadTvMode();
  if (tv_ || tv.on_start) {
    RECT screen{};
    for (const Displays::Display& d : Displays(GetHandle()).List()) {
      if (d.current) {
        screen = d.frame;
      }
      if (!tv.display.empty() && d.id == tv.display) {
        screen = d.frame;
        break;
      }
    }
    if (!::IsRectEmpty(&screen)) {
      cover_ = std::make_unique<WaitingCover>(screen);
      cover_->Draw();
    }
    return;
  }
  cover_ = std::make_unique<WaitingCover>(GetHandle());
  Show();
  cover_->Draw();
}

void FlutterWindow::Ready() {
  if (!waiting_) {
    return;
  }
  waiting_ = false;
  if (::IsWindowVisible(GetHandle())) {
    cover_ = nullptr;
    return;
  }
  Show();
  // Windows lets a window come up softly: the cover stays behind it till
  // then, or the desktop would be seen through.
  if (cover_) {
    ::SetTimer(GetHandle(), kCoverTimer, kCoverStaysMs, nullptr);
  }
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  ShowEarly();

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  if (cover_) {
    cover_->Over(flutter_controller_->view()->GetNativeWindow());
  }

  // PLAY-DSK-003: HDR video in full screen.
  video_window_ = std::make_unique<VideoWindow>(
      GetHandle(), flutter_controller_->engine()->messenger());

  // UI-022: `take` gives Dart the arguments of second starts that came
  // before it listened; new ones arrive as `open` (OpenLinks). `front`: the
  // person is done in the browser (SUB-052).
  links_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "app.kinolune/links",
          &flutter::StandardMethodCodec::GetInstance());
  links_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "front") {
          ComeForward(GetHandle());
          result->Success();
          return;
        }
        if (call.method_name() != "take") {
          result->NotImplemented();
          return;
        }
        flutter::EncodableList list;
        for (const auto& arg : pending_links_) {
          list.emplace_back(arg);
        }
        pending_links_.clear();
        result->Success(flutter::EncodableValue(list));
      });

  // DSN-031: the system "Transparency effects" switch for the glass.
  reduce_transparency_ = SystemReducesTransparency();
  transparency_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "app.kinolune/transparency",
          &flutter::StandardMethodCodec::GetInstance());
  transparency_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() != "get") {
          result->NotImplemented();
          return;
        }
        reduce_transparency_ = SystemReducesTransparency();
        result->Success(flutter::EncodableValue(reduce_transparency_));
      });

  // PLAY-DSK-006: the system media panel shows what Dart plays.
  media_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "app.kinolune/media_session",
          &flutter::StandardMethodCodec::GetInstance());
  media_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "update") {
          const auto* map = std::get_if<flutter::EncodableMap>(call.arguments());
          if (map == nullptr) {
            result->Error("bad_args", "update needs a map");
            return;
          }
          if (!system_media_) {
            system_media_ = std::make_unique<SystemMedia>(
                GetHandle(), kMediaCommandMessage);
          }
          system_media_->Update(MediaInfoOf(*map));
          result->Success();
        } else if (call.method_name() == "clear") {
          if (system_media_) {
            system_media_->Clear();
          }
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  // PLAY-DSK-005: the window made small over the others.
  mini_window_ = std::make_unique<MiniWindow>(GetHandle());
  pip_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "app.kinolune/pip",
          &flutter::StandardMethodCodec::GetInstance());
  pip_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto* map = std::get_if<flutter::EncodableMap>(call.arguments());
        const std::string& method = call.method_name();
        if (method == "isSupported") {
          result->Success(flutter::EncodableValue(true));
        } else if (method == "enter") {
          mini_window_->Enter(
              map ? static_cast<int>(Integer(*map, "width")) : 0,
              map ? static_cast<int>(Integer(*map, "height")) : 0);
          result->Success(flutter::EncodableValue(true));
        } else if (method == "leave") {
          mini_window_->Leave();
          result->Success();
        } else if (method == "drag") {
          mini_window_->Drag();
          result->Success();
        } else if (method == "dim") {
          mini_window_->Dim(map != nullptr && Flag(*map, "on"));
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  // PLAY-DSK-004: the formats the audio device takes untouched.
  passthrough_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "app.kinolune/audio_passthrough",
          &flutter::StandardMethodCodec::GetInstance());
  passthrough_channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() == "spdif") {
          result->Success(flutter::EncodableValue(PassthroughFormats()));
        } else {
          result->NotImplemented();
        }
      });

  // PLAY-DSK-008: the refresh rate of the monitor a film fills.
  display_mode_ = std::make_unique<DisplayMode>(GetHandle());
  display_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "app.kinolune/display",
          &flutter::StandardMethodCodec::GetInstance());
  display_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto* map = std::get_if<flutter::EncodableMap>(call.arguments());
        const std::string& method = call.method_name();
        if (method == "state") {
          DisplayMode::State state;
          if (!display_mode_->Read(&state)) {
            result->Success();
            return;
          }
          flutter::EncodableList rates(state.rates.begin(), state.rates.end());
          result->Success(flutter::EncodableValue(flutter::EncodableMap{
              {flutter::EncodableValue("fullscreen"),
               flutter::EncodableValue(state.fullscreen)},
              {flutter::EncodableValue("width"),
               flutter::EncodableValue(state.width)},
              {flutter::EncodableValue("height"),
               flutter::EncodableValue(state.height)},
              {flutter::EncodableValue("rate"),
               flutter::EncodableValue(state.rate)},
              {flutter::EncodableValue("rates"),
               flutter::EncodableValue(rates)},
          }));
        } else if (method == "set") {
          result->Success(flutter::EncodableValue(
              map != nullptr &&
              display_mode_->Set(static_cast<int>(Integer(*map, "rate")))));
        } else if (method == "restore") {
          display_mode_->Restore();
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  // DSN-063: the monitors, and the window on the one of the TV mode.
  displays_ = std::make_unique<Displays>(GetHandle());
  displays_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "app.kinolune/displays",
          &flutter::StandardMethodCodec::GetInstance());
  displays_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const std::string& method = call.method_name();
        if (method == "list") {
          flutter::EncodableList list;
          for (const Displays::Display& d : displays_->List()) {
            list.push_back(flutter::EncodableValue(flutter::EncodableMap{
                {flutter::EncodableValue("id"), flutter::EncodableValue(d.id)},
                {flutter::EncodableValue("name"),
                 flutter::EncodableValue(d.name)},
                {flutter::EncodableValue("width"),
                 flutter::EncodableValue(
                     static_cast<int>(d.frame.right - d.frame.left))},
                {flutter::EncodableValue("height"),
                 flutter::EncodableValue(
                     static_cast<int>(d.frame.bottom - d.frame.top))},
                {flutter::EncodableValue("primary"),
                 flutter::EncodableValue(d.primary)},
                {flutter::EncodableValue("current"),
                 flutter::EncodableValue(d.current)},
            }));
          }
          result->Success(flutter::EncodableValue(list));
        } else if (method == "move") {
          const auto* id = std::get_if<std::string>(call.arguments());
          result->Success(flutter::EncodableValue(id != nullptr &&
                                                  displays_->MoveTo(*id)));
        } else if (method == "start") {
          // UI-088: where the next start shows itself at once.
          const auto* map =
              std::get_if<flutter::EncodableMap>(call.arguments());
          if (map != nullptr) {
            window_memory::KeepTvMode(
                {Flag(*map, "on"), Text(*map, "display")});
          }
          result->Success();
        } else if (method == "back") {
          displays_->Back();
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Ready();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  graphics_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "app.kinolune/graphics",
          &flutter::StandardMethodCodec::GetInstance());
  graphics_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() != "still") {
          result->NotImplemented();
          return;
        }
        OnDrawingStill();
        result->Success();
      });
  graphics_watch_ =
      std::make_unique<GraphicsWatch>(GetHandle(), kGraphicsLostMessage);

  // BUG-403: that frame is lost when the monitors are off.
  display_wake_ = std::make_unique<DisplayWake>(GetHandle(), [this]() {
    if (flutter_controller_) {
      flutter_controller_->ForceRedraw();
    }
  });

  return true;
}

void FlutterWindow::OpenLinks(std::vector<std::string> args) {
  if (args.empty()) {
    return;
  }
  if (!links_channel_) {
    pending_links_.insert(pending_links_.end(), args.begin(), args.end());
    return;
  }
  flutter::EncodableList list;
  for (const auto& arg : args) {
    list.emplace_back(arg);
  }
  // Dart answers true once it took them; otherwise they wait for `take`.
  auto keep = [this, args]() {
    pending_links_.insert(pending_links_.end(), args.begin(), args.end());
  };
  links_channel_->InvokeMethod(
      "open", std::make_unique<flutter::EncodableValue>(list),
      std::make_unique<flutter::MethodResultFunctions<flutter::EncodableValue>>(
          [keep](const flutter::EncodableValue* result) {
            const bool* taken =
                result ? std::get_if<bool>(result) : nullptr;
            if (taken == nullptr || !*taken) {
              keep();
            }
          },
          [keep](const std::string&, const std::string&,
                 const flutter::EncodableValue*) { keep(); },
          [keep]() { keep(); }));
}

void FlutterWindow::CheckTransparency() {
  if (!transparency_channel_) {
    return;
  }
  const bool reduce = SystemReducesTransparency();
  if (reduce == reduce_transparency_) {
    return;
  }
  reduce_transparency_ = reduce;
  transparency_channel_->InvokeMethod(
      "changed", std::make_unique<flutter::EncodableValue>(reduce));
}

void FlutterWindow::SendMediaCommand(SystemMedia::Command command,
                                     int64_t position_ms) {
  if (!media_channel_) {
    return;
  }
  flutter::EncodableMap args{
      {flutter::EncodableValue("action"),
       flutter::EncodableValue(SystemMedia::Name(command))}};
  if (command == SystemMedia::Command::kSeek) {
    args[flutter::EncodableValue("positionMs")] =
        flutter::EncodableValue(position_ms);
  }
  media_channel_->InvokeMethod("command",
                               std::make_unique<flutter::EncodableValue>(args));
}

void FlutterWindow::OnDrawingStill() {
  if (graphics_lost_ || draw_asked_ || waiting_ || !flutter_controller_ ||
      (started_again_ && ::GetTickCount64() - created_ < kAgainAfterMs)) {
    return;
  }
  draw_asked_ = true;
  flutter_controller_->engine()->SetNextFrameCallback(
      [this]() { draw_asked_ = false; });
  flutter_controller_->ForceRedraw();
  ::SetTimer(GetHandle(), kDrawTimer, kDrawTimerMs, nullptr);
}

void FlutterWindow::OnDrawingLooked() {
  ::KillTimer(GetHandle(), kDrawTimer);
  if (!draw_asked_) {
    return;
  }
  draw_asked_ = false;
  // Nobody sees a window that is put away, and it may not draw at all.
  if (!::IsWindowVisible(GetHandle()) || ::IsIconic(GetHandle())) {
    return;
  }
  drawing_stuck_ = true;
  OnGraphicsLost();
}

void FlutterWindow::OnGraphicsLost() {
  if (graphics_lost_ || !flutter_controller_) {
    return;
  }
  graphics_lost_ = true;
  card_looks_ = 0;
  auto take = [this](std::vector<std::string> args) {
    if (!again_ready_) {
      again_args_ = std::move(args);
      again_ready_ = true;
    }
  };
  graphics_channel_->InvokeMethod(
      "lost", nullptr,
      std::make_unique<flutter::MethodResultFunctions<flutter::EncodableValue>>(
          [take](const flutter::EncodableValue* result) {
            std::vector<std::string> args;
            const auto* list =
                result ? std::get_if<flutter::EncodableList>(result) : nullptr;
            if (list != nullptr) {
              for (const auto& value : *list) {
                if (const auto* text = std::get_if<std::string>(&value)) {
                  args.push_back(*text);
                }
              }
            }
            take(std::move(args));
          },
          [take](const std::string&, const std::string&,
                 const flutter::EncodableValue*) { take({}); },
          [take]() { take({}); }));
  ::SetTimer(GetHandle(), kGraphicsTimer, kGraphicsTimerMs, nullptr);
}

void FlutterWindow::AwaitCard() {
  ++card_looks_;
  if (!again_ready_ && card_looks_ < kDartLooks) {
    return;
  }
  again_ready_ = true;
  // The card is well when the drawing is stuck in its driver, and this process
  // had better not ask that driver for anything more.
  if (!drawing_stuck_) {
    card_works_ = GraphicsWatch::CardWorks() ? card_works_ + 1 : 0;
    if (card_works_ < kCardWorks && card_looks_ < kCardLooks) {
      return;
    }
  }
  ::KillTimer(GetHandle(), kGraphicsTimer);
  again_args_.push_back(
      start_again::ToArgument(start_again::PlaceOf(GetHandle())));
  // The new copy hands over to a window that is on the screen, and waits for
  // one that is not to close the library (main.cpp).
  ::ShowWindow(GetHandle(), SW_HIDE);
  if (start_again::Launch(again_args_)) {
    if (drawing_stuck_) {
      // Letting go of the graphics may wait for the stuck thread for good.
      EndProcessAfterGrace();
    }
    Destroy();
  } else {
    ::ShowWindow(GetHandle(), SW_SHOW);
  }
}

void FlutterWindow::OnDestroy() {
  cover_ = nullptr;
  graphics_watch_ = nullptr;
  graphics_channel_ = nullptr;
  display_wake_ = nullptr;
  video_window_ = nullptr;
  passthrough_channel_ = nullptr;
  display_mode_ = nullptr;
  display_channel_ = nullptr;
  displays_ = nullptr;
  displays_channel_ = nullptr;
  system_media_ = nullptr;
  media_channel_ = nullptr;
  links_channel_ = nullptr;
  transparency_channel_ = nullptr;
  if (flutter_controller_) {
    // The engine shuts down right here, inside WM_DESTROY: the message loop
    // in main.cpp ends only after it, too late to start the countdown.
    EndProcessAfterGrace();
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // DSN-031: Windows broadcasts WM_SETTINGCHANGE ("ImmersiveColorSet") when
  // "Transparency effects" flips; the registry says to which value. Checked
  // before Flutter, which may answer the message itself.
  if (message == WM_SETTINGCHANGE) {
    CheckTransparency();
  }

  // A television was switched off or on.
  if (message == WM_DISPLAYCHANGE && displays_channel_) {
    displays_channel_->InvokeMethod("changed", nullptr);
  }

  // UI-088.
  if (message == WM_TIMER && wparam == kCoverTimer) {
    ::KillTimer(hwnd, kCoverTimer);
    cover_ = nullptr;
    return 0;
  }
  if (cover_ && message == WM_SIZE) {
    cover_->Fill();
  }
  if (message == WM_ENTERSIZEMOVE || message == WM_EXITSIZEMOVE) {
    held_ = message == WM_ENTERSIZEMOVE;
  }
  if (message == WM_EXITSIZEMOVE || message == WM_CLOSE ||
      (message == WM_ENDSESSION && wparam != FALSE) ||
      (message == WM_SIZE && !waiting_ && !held_ &&
       (wparam == SIZE_MAXIMIZED || wparam == SIZE_RESTORED))) {
    window_memory::Keep(hwnd);
  }

  if (message == kMediaCommandMessage) {
    SendMediaCommand(static_cast<SystemMedia::Command>(wparam),
                     static_cast<int64_t>(lparam));
    return 0;
  }

  if (message == kGraphicsLostMessage) {
    OnGraphicsLost();
    return 0;
  }
  if (message == WM_TIMER && wparam == kDrawTimer) {
    OnDrawingLooked();
    return 0;
  }
  if (message == WM_TIMER && wparam == kGraphicsTimer) {
    AwaitCard();
    return 0;
  }

  if (display_wake_ && display_wake_->OnMessage(message, wparam, lparam)) {
    return 0;
  }

  if (video_window_) {
    video_window_->OnMessage(message);
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    case WM_COPYDATA: {
      // UI-022: a second start of the app (main.cpp) hands over its
      // arguments.
      const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
      if (data != nullptr && data->dwData == launch_links::kCopyDataId) {
        OpenLinks(launch_links::Unpack(
            static_cast<const char*>(data->lpData), data->cbData));
        return TRUE;
      }
      break;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
