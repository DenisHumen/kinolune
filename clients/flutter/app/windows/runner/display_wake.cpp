// SPDX-License-Identifier: MPL-2.0
#include "display_wake.h"

#include <wtsapi32.h>

#include <utility>

namespace {

constexpr UINT_PTR kTimer = 0x4B4C0403;

// GUID_CONSOLE_DISPLAY_STATE, by value: no library for one constant.
constexpr GUID kDisplayState = {
    0x6fe69556,
    0x704a,
    0x47a0,
    {0x8f, 0x24, 0xc2, 0x8d, 0x93, 0x6f, 0xda, 0x47}};

// Its values: 0 off, 1 on, 2 dimmed.
constexpr DWORD kDisplayOff = 0;

}  // namespace

DisplayWake::DisplayWake(HWND window, std::function<void()> redraw)
    : window_(window), redraw_(std::move(redraw)) {
  // Windows answers with the state of now, so a start in the dark is known.
  power_ = RegisterPowerSettingNotification(window_, &kDisplayState,
                                            DEVICE_NOTIFY_WINDOW_HANDLE);
  session_ =
      WTSRegisterSessionNotification(window_, NOTIFY_FOR_THIS_SESSION) != 0;
}

DisplayWake::~DisplayWake() {
  KillTimer(window_, kTimer);
  if (power_ != nullptr) {
    UnregisterPowerSettingNotification(power_);
  }
  if (session_) {
    WTSUnRegisterSessionNotification(window_);
  }
}

bool DisplayWake::OnMessage(UINT message, WPARAM wparam, LPARAM lparam) {
  switch (message) {
    case WM_POWERBROADCAST: {
      if (wparam != PBT_POWERSETTINGCHANGE || lparam == 0) {
        return false;
      }
      const auto* setting =
          reinterpret_cast<const POWERBROADCAST_SETTING*>(lparam);
      if (!IsEqualGUID(setting->PowerSetting, kDisplayState) ||
          setting->DataLength < sizeof(DWORD)) {
        return false;
      }
      const bool off =
          *reinterpret_cast<const DWORD*>(setting->Data) == kDisplayOff;
      if (off_ && !off) {
        Begin();
      }
      off_ = off;
      return false;
    }
    case WM_WTSSESSION_CHANGE:
      // Behind the lock screen the picture is not kept either.
      if (wparam == WTS_SESSION_UNLOCK) {
        Begin();
      }
      return false;
    case WM_TIMER:
      if (wparam != kTimer) {
        return false;
      }
      if (--left_ <= 0) {
        KillTimer(window_, kTimer);
      }
      redraw_();
      return true;
  }
  return false;
}

void DisplayWake::Begin() {
  left_ = kTimes;
  SetTimer(window_, kTimer, kEveryMs, nullptr);
  redraw_();
}
