// SPDX-License-Identifier: MPL-2.0
#include "window_memory.h"

#include <cstdio>
#include <cwchar>

#include "window_place.h"

namespace window_memory {

namespace {

// The installer removes it with the app (kinolune.iss).
constexpr wchar_t kKey[] = L"Software\\app.kinolune.Kinolune";
constexpr wchar_t kPlace[] = L"WindowPlace";
constexpr wchar_t kTvStart[] = L"TvModeOnStart";
constexpr wchar_t kTvDisplay[] = L"TvModeDisplay";

// SetWindowPlacement counts from the corner of the work area of the monitor,
// not from that of the screen: they differ with a taskbar at the top or left.
POINT WorkOffset(const RECT& rect, MONITORINFO* info) {
  info->cbSize = sizeof(*info);
  if (!::GetMonitorInfo(::MonitorFromRect(&rect, MONITOR_DEFAULTTONEAREST),
                        info)) {
    *info = {};
  }
  return {info->rcWork.left - info->rcMonitor.left,
          info->rcWork.top - info->rcMonitor.top};
}

}  // namespace

void Keep(HWND window) {
  if (!::IsWindowVisible(window)) {
    return;
  }
  const LONG_PTR style = ::GetWindowLongPtr(window, GWL_STYLE);
  if ((style & WS_OVERLAPPEDWINDOW) != WS_OVERLAPPEDWINDOW) {
    return;
  }
  start_again::Place place = start_again::PlaceOf(window);
  // Beside another window (Snap) it is «normal», and its real place is not
  // the one of the placement.
  if (!place.maximized && !place.minimized) {
    RECT rect{};
    MONITORINFO info{};
    if (::GetWindowRect(window, &rect)) {
      const POINT offset = WorkOffset(rect, &info);
      ::OffsetRect(&rect, -offset.x, -offset.y);
      place.normal = rect;
    }
  }
  if (::IsRectEmpty(&place.normal)) {
    return;
  }
  wchar_t text[96];
  const int length = ::swprintf_s(
      text, L"%ld,%ld,%ld,%ld,%d", place.normal.left, place.normal.top,
      place.normal.right, place.normal.bottom, place.maximized ? 1 : 0);
  if (length > 0) {
    ::RegSetKeyValueW(HKEY_CURRENT_USER, kKey, kPlace, REG_SZ, text,
                      static_cast<DWORD>((length + 1) * sizeof(wchar_t)));
  }
}

bool Read(start_again::Place* place) {
  wchar_t text[96];
  DWORD size = sizeof(text);
  if (::RegGetValueW(HKEY_CURRENT_USER, kKey, kPlace, RRF_RT_REG_SZ, nullptr,
                     text, &size) != ERROR_SUCCESS) {
    return false;
  }
  RECT rect{};
  int maximized = 0;
  if (::swscanf_s(text, L"%ld,%ld,%ld,%ld,%d", &rect.left, &rect.top,
                  &rect.right, &rect.bottom, &maximized) != 5 ||
      ::IsRectEmpty(&rect)) {
    return false;
  }
  MONITORINFO info{};
  const POINT offset = WorkOffset(rect, &info);
  ::OffsetRect(&rect, offset.x, offset.y);
  rect = PlaceInSight(rect, info.rcWork);
  ::OffsetRect(&rect, -offset.x, -offset.y);
  place->normal = rect;
  place->maximized = maximized != 0;
  place->minimized = false;
  return true;
}

void KeepTvMode(const TvMode& mode) {
  const DWORD on = mode.on_start ? 1 : 0;
  ::RegSetKeyValueW(HKEY_CURRENT_USER, kKey, kTvStart, REG_DWORD, &on,
                    sizeof(on));
  // In UTF-8, as the id comes from Displays and goes back to it.
  ::RegSetKeyValueW(HKEY_CURRENT_USER, kKey, kTvDisplay, REG_BINARY,
                    mode.display.data(),
                    static_cast<DWORD>(mode.display.size()));
}

TvMode ReadTvMode() {
  TvMode mode;
  DWORD on = 0;
  DWORD size = sizeof(on);
  mode.on_start = ::RegGetValueW(HKEY_CURRENT_USER, kKey, kTvStart,
                                 RRF_RT_REG_DWORD, nullptr, &on,
                                 &size) == ERROR_SUCCESS &&
                  on != 0;
  char id[1024];
  size = sizeof(id);
  if (::RegGetValueW(HKEY_CURRENT_USER, kKey, kTvDisplay, RRF_RT_REG_BINARY,
                     nullptr, id, &size) == ERROR_SUCCESS) {
    mode.display.assign(id, size);
  }
  return mode;
}

}  // namespace window_memory
