// SPDX-License-Identifier: MPL-2.0
#include "video_window.h"

#include <dwmapi.h>
#include <dxgi1_6.h>
#include <flutter/standard_method_codec.h>
#include <wrl/client.h>

#include <string>

namespace {

using Microsoft::WRL::ComPtr;

constexpr wchar_t kClassName[] = L"KinoluneVideo";

void RegisterVideoClass() {
  static const bool registered = [] {
    WNDCLASSW window_class = {};
    window_class.lpfnWndProc = DefWindowProcW;
    window_class.hInstance = GetModuleHandleW(nullptr);
    window_class.hbrBackground =
        static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH));
    window_class.lpszClassName = kClassName;
    return RegisterClassW(&window_class) != 0;
  }();
  (void)registered;
}

int Integer(const flutter::EncodableMap& map, const char* key) {
  const auto it = map.find(flutter::EncodableValue(key));
  return it == map.end() || it->second.IsNull()
             ? 0
             : static_cast<int>(it->second.LongValue());
}

// A window handle has 32 bits that mean something, in 64-bit Windows as well.
int64_t Handle(HWND window) {
  return static_cast<int64_t>(reinterpret_cast<intptr_t>(window));
}

// Blur behind nothing: the window takes the alpha of its pixels. Extending the
// frame over the window does it as well, but not under a title bar: there
// Windows puts its own material behind the pixels.
void LetThrough(HWND window, bool on) {
  const HRGN nowhere = CreateRectRgn(0, 0, -1, -1);
  DWM_BLURBEHIND blur = {};
  blur.dwFlags = DWM_BB_ENABLE | DWM_BB_BLURREGION;
  blur.fEnable = on;
  blur.hRgnBlur = nowhere;
  DwmEnableBlurBehindWindow(window, &blur);
  DeleteObject(nowhere);
}

}  // namespace

VideoWindow::VideoWindow(HWND window, flutter::BinaryMessenger* messenger)
    : window_(window),
      channel_(std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "app.kinolune/video_window",
          &flutter::StandardMethodCodec::GetInstance())) {
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const std::string& method = call.method_name();
        const auto* map = std::get_if<flutter::EncodableMap>(call.arguments());
        if (method == "hdr") {
          result->Success(flutter::EncodableValue(Fullscreen() && Hdr()));
        } else if (method == "open") {
          result->Success(flutter::EncodableValue(Handle(Open())));
        } else if (method == "place") {
          if (picture_ != nullptr && map != nullptr) {
            place_ = {Integer(*map, "x"), Integer(*map, "y"),
                      Integer(*map, "width"), Integer(*map, "height")};
            Follow();
          }
          result->Success();
        } else if (method == "close") {
          // The next player may have opened its own already.
          if (map != nullptr &&
              Integer(*map, "handle") == static_cast<int>(Handle(picture_))) {
            Close();
          }
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
}

VideoWindow::~VideoWindow() {
  channel_->SetMethodCallHandler(nullptr);
  Close();
}

void VideoWindow::OnMessage(UINT message) {
  switch (message) {
    case WM_WINDOWPOSCHANGED:
      Follow();
      break;
    // "Use HDR" comes as a change of the display.
    case WM_DISPLAYCHANGE:
      channel_->InvokeMethod("changed", nullptr);
      break;
  }
}

bool VideoWindow::Fullscreen() const {
  MONITORINFO monitor = {sizeof(monitor)};
  RECT frame;
  if (IsIconic(window_) ||
      !GetMonitorInfoW(MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST),
                       &monitor) ||
      !GetWindowRect(window_, &frame)) {
    return false;
  }
  // A maximized window reaches past the edges too, but keeps its title bar.
  const bool framed =
      (GetWindowLongPtr(window_, GWL_STYLE) & WS_CAPTION) == WS_CAPTION;
  const RECT& r = monitor.rcMonitor;
  return !framed && frame.left <= r.left && frame.top <= r.top &&
         frame.right >= r.right && frame.bottom >= r.bottom;
}

bool VideoWindow::Hdr() const {
  const HMONITOR monitor = MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST);
  // A new factory each time: an old one keeps the answers of its start.
  ComPtr<IDXGIFactory1> factory;
  if (FAILED(CreateDXGIFactory1(IID_PPV_ARGS(&factory)))) {
    return false;
  }
  ComPtr<IDXGIAdapter1> adapter;
  for (UINT a = 0; factory->EnumAdapters1(a, &adapter) == S_OK; ++a) {
    ComPtr<IDXGIOutput> output;
    for (UINT o = 0; adapter->EnumOutputs(o, &output) == S_OK; ++o) {
      ComPtr<IDXGIOutput6> output6;
      DXGI_OUTPUT_DESC1 desc;
      if (SUCCEEDED(output.As(&output6)) &&
          SUCCEEDED(output6->GetDesc1(&desc)) && desc.Monitor == monitor) {
        return desc.ColorSpace == DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020;
      }
    }
  }
  return false;
}

HWND VideoWindow::Open() {
  Close();
  RegisterVideoClass();
  const HINSTANCE instance = GetModuleHandleW(nullptr);
  host_ = CreateWindowExW(WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW, kClassName, L"",
                          WS_POPUP | WS_CLIPCHILDREN | WS_DISABLED, 0, 0, 0, 0,
                          nullptr, nullptr, instance, nullptr);
  if (host_ == nullptr) {
    return nullptr;
  }
  RECT area;
  GetClientRect(window_, &area);
  place_ = {0, 0, area.right, area.bottom};
  picture_ = CreateWindowExW(0, kClassName, L"",
                             WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN, 0, 0,
                             area.right, area.bottom, host_, nullptr, instance,
                             nullptr);
  if (picture_ == nullptr) {
    Close();
    return nullptr;
  }
  Follow();
  LetThrough(window_, true);
  return picture_;
}

void VideoWindow::Close() {
  if (host_ == nullptr) {
    return;
  }
  LetThrough(window_, false);
  // Its child goes with it.
  DestroyWindow(host_);
  host_ = nullptr;
  picture_ = nullptr;
}

void VideoWindow::Follow() {
  if (picture_ == nullptr) {
    return;
  }
  if (IsIconic(window_) || !IsWindowVisible(window_)) {
    ShowWindow(host_, SW_HIDE);
    return;
  }
  // All the app's window, its title bar as well: then both have the same
  // corners, which Windows 11 rounds.
  RECT frame;
  if (FAILED(DwmGetWindowAttribute(window_, DWMWA_EXTENDED_FRAME_BOUNDS, &frame,
                                   sizeof(frame)))) {
    GetWindowRect(window_, &frame);
  }
  const DWM_WINDOW_CORNER_PREFERENCE corners =
      Fullscreen() || IsZoomed(window_) ? DWMWCP_DONOTROUND : DWMWCP_ROUND;
  DwmSetWindowAttribute(host_, DWMWA_WINDOW_CORNER_PREFERENCE, &corners,
                        sizeof(corners));
  SetWindowPos(host_, window_, frame.left, frame.top, frame.right - frame.left,
               frame.bottom - frame.top, SWP_NOACTIVATE | SWP_SHOWWINDOW);
  POINT corner = {0, 0};
  ClientToScreen(window_, &corner);
  SetWindowPos(picture_, nullptr, corner.x - frame.left + place_.x,
               corner.y - frame.top + place_.y, place_.width, place_.height,
               SWP_NOZORDER | SWP_NOACTIVATE);
}
