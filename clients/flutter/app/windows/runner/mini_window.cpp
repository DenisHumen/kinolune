// SPDX-License-Identifier: MPL-2.0
#include "mini_window.h"

namespace {

constexpr wchar_t kShadeClass[] = L"KINOLUNE_SHADE";
// Logical pixels.
constexpr int kWidth = 420;
constexpr int kMargin = 20;
constexpr BYTE kShadeAlpha = 217;  // 85 %

struct ShadeContext {
  HMONITOR skip;
  std::vector<HWND>* shades;
};

BOOL CALLBACK AddShade(HMONITOR monitor, HDC, LPRECT, LPARAM param) {
  auto* context = reinterpret_cast<ShadeContext*>(param);
  if (monitor == context->skip) {
    return TRUE;
  }
  MONITORINFO info = {sizeof(MONITORINFO)};
  if (!GetMonitorInfo(monitor, &info)) {
    return TRUE;
  }
  const RECT& r = info.rcMonitor;
  // Transparent to the mouse: what is under it can still be used.
  HWND shade = CreateWindowEx(
      WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOPMOST | WS_EX_TOOLWINDOW |
          WS_EX_NOACTIVATE,
      kShadeClass, L"", WS_POPUP, r.left, r.top, r.right - r.left,
      r.bottom - r.top, nullptr, nullptr, GetModuleHandle(nullptr), nullptr);
  if (shade != nullptr) {
    SetLayeredWindowAttributes(shade, 0, kShadeAlpha, LWA_ALPHA);
    ShowWindow(shade, SW_SHOWNOACTIVATE);
    context->shades->push_back(shade);
  }
  return TRUE;
}

}  // namespace

MiniWindow::~MiniWindow() { Dim(false); }

void MiniWindow::Enter(int width, int height) {
  if (small_ || !GetWindowPlacement(window_, &placement_)) {
    return;
  }
  small_ = true;
  style_ = GetWindowLongPtr(window_, GWL_STYLE);
  if (IsZoomed(window_)) {
    ShowWindow(window_, SW_RESTORE);
  }
  // No title bar; the edges still resize it.
  SetWindowLongPtr(window_, GWL_STYLE,
                   (style_ & ~static_cast<LONG_PTR>(WS_OVERLAPPEDWINDOW)) |
                       WS_POPUP | WS_THICKFRAME);

  const double aspect =
      width > 0 && height > 0 ? static_cast<double>(width) / height : 16.0 / 9;
  const double scale = GetDpiForWindow(window_) / 96.0;
  const double logical = aspect >= 1 ? kWidth : kWidth * aspect;
  const int w = static_cast<int>(logical * scale);
  const int h = static_cast<int>(logical / aspect * scale);
  const int margin = static_cast<int>(kMargin * scale);
  MONITORINFO info = {sizeof(MONITORINFO)};
  GetMonitorInfo(MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST), &info);
  SetWindowPos(window_, HWND_TOPMOST, info.rcWork.right - w - margin,
               info.rcWork.bottom - h - margin, w, h,
               SWP_FRAMECHANGED | SWP_SHOWWINDOW);
}

void MiniWindow::Leave() {
  if (!small_) {
    return;
  }
  small_ = false;
  SetWindowLongPtr(window_, GWL_STYLE, style_);
  SetWindowPos(window_, HWND_NOTOPMOST, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_FRAMECHANGED);
  SetWindowPlacement(window_, &placement_);
  SetForegroundWindow(window_);
}

void MiniWindow::Drag() {
  // Posted: the system's move loop must not run inside the call from Dart.
  ReleaseCapture();
  PostMessage(window_, WM_SYSCOMMAND, SC_MOVE | HTCAPTION, 0);
}

void MiniWindow::Dim(bool on) {
  for (HWND shade : shades_) {
    DestroyWindow(shade);
  }
  shades_.clear();
  if (!on) {
    return;
  }
  static const ATOM registered = [] {
    WNDCLASS wc = {};
    wc.lpfnWndProc = DefWindowProc;
    wc.hInstance = GetModuleHandle(nullptr);
    wc.hbrBackground = static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH));
    wc.lpszClassName = kShadeClass;
    return RegisterClass(&wc);
  }();
  if (registered == 0) {
    return;
  }
  ShadeContext context = {MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST),
                          &shades_};
  EnumDisplayMonitors(nullptr, nullptr, AddShade,
                      reinterpret_cast<LPARAM>(&context));
}
