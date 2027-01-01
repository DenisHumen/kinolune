// SPDX-License-Identifier: MPL-2.0
#include "waiting_cover.h"

#include "resource.h"
#include "win32_window.h"

namespace {

constexpr wchar_t kClass[] = L"KINOLUNE_WAITING";
// Logical pixels.
constexpr int kIcon = 96;

}  // namespace

// static
void WaitingCover::Register() {
  WNDCLASS window_class{};
  window_class.hCursor = ::LoadCursor(nullptr, IDC_ARROW);
  window_class.lpszClassName = kClass;
  window_class.style = CS_HREDRAW | CS_VREDRAW;
  window_class.hInstance = ::GetModuleHandle(nullptr);
  window_class.lpfnWndProc = WndProc;
  ::RegisterClass(&window_class);
}

WaitingCover::WaitingCover(const RECT& screen) {
  Register();
  // Not a second button on the taskbar.
  window_ = ::CreateWindowEx(
      WS_EX_TOOLWINDOW, kClass, L"Kinolune", WS_POPUP, screen.left, screen.top,
      screen.right - screen.left, screen.bottom - screen.top, nullptr, nullptr,
      ::GetModuleHandle(nullptr), nullptr);
  ::ShowWindow(window_, SW_SHOW);
}

WaitingCover::WaitingCover(HWND parent) : parent_(parent) {
  Register();
  RECT area{};
  ::GetClientRect(parent_, &area);
  window_ = ::CreateWindowEx(
      WS_EX_NOPARENTNOTIFY, kClass, L"", WS_CHILD | WS_VISIBLE | WS_CLIPSIBLINGS,
      0, 0, area.right, area.bottom, parent_, nullptr,
      ::GetModuleHandle(nullptr), nullptr);
}

WaitingCover::~WaitingCover() {
  if (window_ != nullptr) {
    ::DestroyWindow(window_);
  }
  ::UnregisterClass(kClass, ::GetModuleHandle(nullptr));
}

void WaitingCover::Draw() {
  Fill();
  ::UpdateWindow(window_);
}

void WaitingCover::Over(HWND view) {
  ::SetWindowLongPtr(view, GWL_STYLE,
                     ::GetWindowLongPtr(view, GWL_STYLE) | WS_CLIPSIBLINGS);
  Fill();
}

void WaitingCover::Fill() {
  if (parent_ == nullptr) {
    return;
  }
  RECT area{};
  ::GetClientRect(parent_, &area);
  ::SetWindowPos(window_, HWND_TOP, 0, 0, area.right, area.bottom,
                 SWP_NOACTIVATE);
}

// static
LRESULT CALLBACK WaitingCover::WndProc(HWND window, UINT message, WPARAM wparam,
                                       LPARAM lparam) noexcept {
  switch (message) {
    case WM_ERASEBKGND:
      return 1;
    case WM_CLOSE:
      // It goes when the picture is there.
      return 0;
    case WM_PAINT:
      Paint(window);
      return 0;
  }
  return ::DefWindowProc(window, message, wparam, lparam);
}

// static
void WaitingCover::Paint(HWND window) {
  PAINTSTRUCT paint;
  HDC dc = ::BeginPaint(window, &paint);
  RECT area{};
  ::GetClientRect(window, &area);
  HBRUSH background = ::CreateSolidBrush(kWindowBackground);
  ::FillRect(dc, &area, background);
  ::DeleteObject(background);
  const int size = ::MulDiv(kIcon, ::GetDpiForWindow(window), 96);
  auto icon = static_cast<HICON>(
      ::LoadImageW(::GetModuleHandle(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON),
                   IMAGE_ICON, size, size, LR_DEFAULTCOLOR));
  if (icon != nullptr) {
    ::DrawIconEx(dc, (area.right - size) / 2, (area.bottom - size) / 2, icon,
                 size, size, 0, nullptr, DI_NORMAL);
    ::DestroyIcon(icon);
  }
  ::EndPaint(window, &paint);
}
