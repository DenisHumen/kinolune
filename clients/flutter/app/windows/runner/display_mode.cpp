// SPDX-License-Identifier: MPL-2.0
#include "display_mode.h"

#include <algorithm>

namespace {

bool MonitorOf(HWND window, MONITORINFOEXW* info) {
  *info = {};
  info->cbSize = sizeof(*info);
  return GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST),
                         info) != 0;
}

bool CurrentMode(const wchar_t* device, DEVMODEW* mode) {
  *mode = {};
  mode->dmSize = sizeof(*mode);
  return EnumDisplaySettingsW(device, ENUM_CURRENT_SETTINGS, mode) != 0;
}

}  // namespace

bool DisplayMode::Read(State* state) const {
  MONITORINFOEXW monitor;
  DEVMODEW current;
  RECT frame;
  if (!MonitorOf(window_, &monitor) ||
      !CurrentMode(monitor.szDevice, &current) ||
      !GetWindowRect(window_, &frame)) {
    return false;
  }
  const RECT& r = monitor.rcMonitor;
  // A maximized window reaches past the edges too, but keeps its title bar.
  const bool framed =
      (GetWindowLongPtr(window_, GWL_STYLE) & WS_CAPTION) == WS_CAPTION;
  state->fullscreen = !framed && !IsIconic(window_) && frame.left <= r.left &&
                      frame.top <= r.top && frame.right >= r.right &&
                      frame.bottom >= r.bottom;
  state->width = static_cast<int>(current.dmPelsWidth);
  state->height = static_cast<int>(current.dmPelsHeight);
  state->rate = static_cast<int>(current.dmDisplayFrequency);

  DEVMODEW mode = {};
  mode.dmSize = sizeof(mode);
  for (DWORD i = 0; EnumDisplaySettingsW(monitor.szDevice, i, &mode); ++i) {
    const int rate = static_cast<int>(mode.dmDisplayFrequency);
    // 0 and 1 stand for "the default of the hardware".
    if (mode.dmPelsWidth == current.dmPelsWidth &&
        mode.dmPelsHeight == current.dmPelsHeight &&
        mode.dmBitsPerPel == current.dmBitsPerPel &&
        (mode.dmDisplayFlags & DM_INTERLACED) == 0 && rate > 1 &&
        std::find(state->rates.begin(), state->rates.end(), rate) ==
            state->rates.end()) {
      state->rates.push_back(rate);
    }
  }
  return true;
}

bool DisplayMode::Set(int rate) {
  MONITORINFOEXW monitor;
  DEVMODEW mode;
  if (!MonitorOf(window_, &monitor)) {
    return false;
  }
  // The film moved to another monitor: the first one is done with.
  if (!changed_.empty() && changed_ != monitor.szDevice) {
    Restore();
  }
  if (!CurrentMode(monitor.szDevice, &mode)) {
    return false;
  }
  mode.dmDisplayFrequency = static_cast<DWORD>(rate);
  mode.dmFields =
      DM_PELSWIDTH | DM_PELSHEIGHT | DM_BITSPERPEL | DM_DISPLAYFREQUENCY;
  if (ChangeDisplaySettingsExW(monitor.szDevice, &mode, nullptr, CDS_TEST,
                               nullptr) != DISP_CHANGE_SUCCESSFUL ||
      ChangeDisplaySettingsExW(monitor.szDevice, &mode, nullptr,
                               CDS_FULLSCREEN,
                               nullptr) != DISP_CHANGE_SUCCESSFUL) {
    return false;
  }
  changed_ = monitor.szDevice;
  return true;
}

void DisplayMode::Restore() {
  if (changed_.empty()) {
    return;
  }
  const std::wstring device = changed_;
  changed_.clear();
  ChangeDisplaySettingsExW(device.c_str(), nullptr, nullptr, 0, nullptr);
}
