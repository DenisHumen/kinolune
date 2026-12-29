// SPDX-License-Identifier: MPL-2.0
//
// BUG-403: the picture is asked for again when the monitors are back. No
// monitor is touched and no window is shown: the messages of Windows are sent
// to a hidden window by hand; only the first one comes from Windows itself.
//
// Not part of the app's build or of CI. From a "x64 Native Tools" prompt, in
// clients/flutter/app/windows:
//
//   cl /nologo /std:c++17 /EHsc /W4 /WX /DUNICODE /D_UNICODE /I runner ^
//     test\display_wake_test.cpp runner\display_wake.cpp ^
//     user32.lib wtsapi32.lib /Fe:%TEMP%\display_wake_test.exe

#include <windows.h>
#include <wtsapi32.h>

#include <cstdio>
#include <cstring>
#include <memory>

#include "display_wake.h"

namespace {

std::unique_ptr<DisplayWake> wake;
int redraws = 0;
int from_windows = 0;
int failed = 0;
int checks = 0;

LRESULT CALLBACK Proc(HWND window, UINT message, WPARAM wparam,
                      LPARAM lparam) {
  if (message == WM_POWERBROADCAST && wparam == PBT_POWERSETTINGCHANGE) {
    ++from_windows;
  }
  if (wake && wake->OnMessage(message, wparam, lparam)) {
    return 0;
  }
  return DefWindowProcW(window, message, wparam, lparam);
}

void Run(DWORD ms) {
  const ULONGLONG end = GetTickCount64() + ms;
  while (GetTickCount64() < end) {
    MSG msg;
    while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
      DispatchMessageW(&msg);
    }
    Sleep(5);
  }
}

void Display(HWND window, DWORD state) {
  constexpr GUID kGuid = {0x6fe69556,
                          0x704a,
                          0x47a0,
                          {0x8f, 0x24, 0xc2, 0x8d, 0x93, 0x6f, 0xda, 0x47}};
  alignas(POWERBROADCAST_SETTING) BYTE raw[sizeof(POWERBROADCAST_SETTING) + 8] =
      {};
  auto* setting = reinterpret_cast<POWERBROADCAST_SETTING*>(raw);
  setting->PowerSetting = kGuid;
  setting->DataLength = sizeof(state);
  std::memcpy(setting->Data, &state, sizeof(state));
  SendMessageW(window, WM_POWERBROADCAST, PBT_POWERSETTINGCHANGE,
               reinterpret_cast<LPARAM>(setting));
}

void Check(bool ok, const char* what) {
  ++checks;
  if (!ok) {
    ++failed;
  }
  std::printf("%s  %s\n", ok ? "ok  " : "FAIL", what);
}

}  // namespace

int main() {
  WNDCLASSW window_class = {};
  window_class.lpfnWndProc = Proc;
  window_class.hInstance = GetModuleHandleW(nullptr);
  window_class.lpszClassName = L"KinoluneDisplayWakeTest";
  RegisterClassW(&window_class);
  const HWND window =
      CreateWindowW(window_class.lpszClassName, L"", WS_OVERLAPPEDWINDOW, 0, 0,
                    100, 100, nullptr, nullptr, window_class.hInstance, nullptr);
  constexpr int kAll = DisplayWake::kTimes + 1;
  constexpr DWORD kLong = DisplayWake::kEveryMs * (DisplayWake::kTimes + 4);

  wake = std::make_unique<DisplayWake>(window, [] { ++redraws; });
  Run(500);
  Check(from_windows > 0, "Windows tells the state of the display at once");

  // From here the display is what the test says.
  Display(window, 1);
  Run(DisplayWake::kEveryMs * 2);
  redraws = 0;
  Display(window, 1);
  Display(window, 2);
  Display(window, 1);
  Run(DisplayWake::kEveryMs * 2);
  Check(redraws == 0, "a display that was on all the time asks for nothing");

  Display(window, 0);
  Run(DisplayWake::kEveryMs * 2);
  Check(redraws == 0, "nothing is drawn in the dark");
  Display(window, 1);
  Check(redraws == 1, "the picture is asked for as the display is back");
  Run(2000);
  Check(redraws >= 5, "and again within the first 2 s");
  Run(kLong);
  Check(redraws == kAll, "and then no more");

  redraws = 0;
  SendMessageW(window, WM_WTSSESSION_CHANGE, WTS_SESSION_LOCK, 0);
  Check(redraws == 0, "locking asks for nothing");
  SendMessageW(window, WM_WTSSESSION_CHANGE, WTS_SESSION_UNLOCK, 0);
  Check(redraws == 1, "unlocking asks for the picture");

  wake = nullptr;
  redraws = 0;
  Run(DisplayWake::kEveryMs * 3);
  Check(redraws == 0, "a closed window stops asking");
  DestroyWindow(window);
  std::printf("%d checks, %d failed\n", checks, failed);
  return failed == 0 ? 0 : 1;
}
