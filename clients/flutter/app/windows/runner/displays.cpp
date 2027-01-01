// SPDX-License-Identifier: MPL-2.0
#include "displays.h"

#include <algorithm>

#include "utils.h"

namespace {

struct Known {
  std::wstring device;
  std::string id;
  std::string name;
};

// The monitors behind the \\.\DISPLAYn of GDI.
std::vector<Known> KnownMonitors() {
  std::vector<Known> known;
  std::vector<DISPLAYCONFIG_PATH_INFO> paths;
  std::vector<DISPLAYCONFIG_MODE_INFO> modes;
  LONG status = ERROR_INSUFFICIENT_BUFFER;
  // The set may change between the two calls.
  for (int i = 0; i < 3 && status == ERROR_INSUFFICIENT_BUFFER; ++i) {
    UINT32 path_count = 0;
    UINT32 mode_count = 0;
    if (GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &path_count,
                                    &mode_count) != ERROR_SUCCESS) {
      return known;
    }
    paths.resize(path_count);
    modes.resize(mode_count);
    status = QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &path_count,
                                paths.data(), &mode_count, modes.data(),
                                nullptr);
    paths.resize(status == ERROR_SUCCESS ? path_count : 0);
  }
  for (const DISPLAYCONFIG_PATH_INFO& path : paths) {
    DISPLAYCONFIG_SOURCE_DEVICE_NAME source = {};
    source.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME;
    source.header.size = sizeof(source);
    source.header.adapterId = path.sourceInfo.adapterId;
    source.header.id = path.sourceInfo.id;
    DISPLAYCONFIG_TARGET_DEVICE_NAME target = {};
    target.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME;
    target.header.size = sizeof(target);
    target.header.adapterId = path.targetInfo.adapterId;
    target.header.id = path.targetInfo.id;
    if (DisplayConfigGetDeviceInfo(&source.header) != ERROR_SUCCESS ||
        DisplayConfigGetDeviceInfo(&target.header) != ERROR_SUCCESS) {
      continue;
    }
    known.push_back({source.viewGdiDeviceName,
                     Utf8FromUtf16(target.monitorDevicePath),
                     Utf8FromUtf16(target.monitorFriendlyDeviceName)});
  }
  return known;
}

struct Found {
  HMONITOR monitor;
  MONITORINFOEXW info;
};

BOOL CALLBACK AddMonitor(HMONITOR monitor, HDC, LPRECT, LPARAM data) {
  Found found = {monitor, {}};
  found.info.cbSize = sizeof(found.info);
  if (GetMonitorInfoW(monitor, &found.info)) {
    reinterpret_cast<std::vector<Found>*>(data)->push_back(found);
  }
  return TRUE;
}

std::vector<Found> Monitors() {
  std::vector<Found> monitors;
  EnumDisplayMonitors(nullptr, nullptr, AddMonitor,
                      reinterpret_cast<LPARAM>(&monitors));
  return monitors;
}

Displays::Display Describe(const Found& found, const std::vector<Known>& known,
                           HMONITOR current) {
  Displays::Display display;
  display.frame = found.info.rcMonitor;
  display.primary = (found.info.dwFlags & MONITORINFOF_PRIMARY) != 0;
  display.current = found.monitor == current;
  // A mirrored desktop has two monitors behind one device: the first.
  for (const Known& k : known) {
    if (k.device == found.info.szDevice) {
      display.id = k.id;
      display.name = k.name;
      break;
    }
  }
  if (display.id.empty()) {
    display.id = Utf8FromUtf16(found.info.szDevice);
  }
  return display;
}

}  // namespace

std::vector<Displays::Display> Displays::List() const {
  const std::vector<Known> known = KnownMonitors();
  const HMONITOR current = MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST);
  std::vector<Display> list;
  for (const Found& found : Monitors()) {
    list.push_back(Describe(found, known, current));
  }
  std::sort(list.begin(), list.end(), [](const Display& a, const Display& b) {
    return a.frame.left != b.frame.left ? a.frame.left < b.frame.left
                                        : a.frame.top < b.frame.top;
  });
  return list;
}

bool Displays::MoveTo(const std::string& id) {
  const std::vector<Known> known = KnownMonitors();
  const HMONITOR current = MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST);
  for (const Found& found : Monitors()) {
    const Display display = Describe(found, known, current);
    if (display.id != id) {
      continue;
    }
    if (display.current) {
      return true;
    }
    if (!moved_) {
      before_.length = sizeof(before_);
      moved_ = GetWindowPlacement(window_, &before_) != 0;
    }
    if (IsZoomed(window_) || IsIconic(window_)) {
      ShowWindow(window_, SW_RESTORE);
    }
    RECT frame;
    GetWindowRect(window_, &frame);
    const RECT& work = found.info.rcWork;
    const LONG width =
        std::min(frame.right - frame.left, work.right - work.left);
    const LONG height =
        std::min(frame.bottom - frame.top, work.bottom - work.top);
    return SetWindowPos(window_, nullptr,
                        work.left + (work.right - work.left - width) / 2,
                        work.top + (work.bottom - work.top - height) / 2, width,
                        height, SWP_NOACTIVATE | SWP_NOZORDER) != 0;
  }
  return false;
}

void Displays::Back() {
  if (!moved_) {
    return;
  }
  moved_ = false;
  // Windows itself brings a window back whose monitor is gone.
  SetWindowPlacement(window_, &before_);
}
