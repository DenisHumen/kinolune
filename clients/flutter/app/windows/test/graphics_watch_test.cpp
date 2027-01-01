// SPDX-License-Identifier: MPL-2.0
//
// BUG-427: the window is told once when its graphics device is taken away, and
// the place of the window and the arguments reach the next start whole. The
// device is one of the software card (WARP), taken away on purpose: nothing of
// the screen or of the real card is touched, and no window is shown.
//
// Not part of the app's build or of CI. From a "x64 Native Tools" prompt, in
// clients/flutter/app/windows:
//
//   cl /nologo /std:c++17 /EHsc /W4 /WX /DUNICODE /D_UNICODE /DNOMINMAX ^
//     /I runner test\graphics_watch_test.cpp runner\graphics_watch.cpp ^
//     runner\start_again.cpp user32.lib shell32.lib d3d11.lib d3d12.lib ^
//     dxgi.lib /Fe:%TEMP%\graphics_watch_test.exe

#include <d3d11on12.h>
#include <d3d12.h>
#include <dxgi1_4.h>
#include <shellapi.h>
#include <windows.h>
#include <wrl/client.h>

#include <cstdio>
#include <memory>

#include "graphics_watch.h"
#include "start_again.h"

using Microsoft::WRL::ComPtr;

namespace {

constexpr UINT kLost = WM_APP + 1;
int lost = 0;
int failed = 0;

void Check(bool ok, const char* what) {
  std::printf("%s %s\n", ok ? "ok  " : "FAIL", what);
  failed += ok ? 0 : 1;
}

LRESULT CALLBACK Proc(HWND window, UINT message, WPARAM w, LPARAM l) {
  if (message == kLost) {
    ++lost;
    return 0;
  }
  return ::DefWindowProc(window, message, w, l);
}

void Run(DWORD ms) {
  const ULONGLONG until = ::GetTickCount64() + ms;
  while (::GetTickCount64() < until) {
    MSG message;
    while (::PeekMessage(&message, nullptr, 0, 0, PM_REMOVE)) {
      ::DispatchMessage(&message);
    }
    ::Sleep(5);
  }
}

// A device of the software card over a D3D12 one, which can be removed.
bool Make(ComPtr<ID3D12Device5>* below, ComPtr<ID3D11Device>* device) {
  ComPtr<IDXGIFactory4> factory;
  ComPtr<IDXGIAdapter> warp;
  ComPtr<ID3D12CommandQueue> queue;
  if (FAILED(::CreateDXGIFactory1(IID_PPV_ARGS(&factory))) ||
      FAILED(factory->EnumWarpAdapter(IID_PPV_ARGS(&warp))) ||
      FAILED(::D3D12CreateDevice(warp.Get(), D3D_FEATURE_LEVEL_11_0,
                                 IID_PPV_ARGS(below->GetAddressOf())))) {
    return false;
  }
  const D3D12_COMMAND_QUEUE_DESC desc{};
  if (FAILED((*below)->CreateCommandQueue(&desc, IID_PPV_ARGS(&queue)))) {
    return false;
  }
  IUnknown* queues[] = {queue.Get()};
  return SUCCEEDED(::D3D11On12CreateDevice(
      below->Get(), 0, nullptr, 0, queues, 1, 0,
      device->ReleaseAndGetAddressOf(), nullptr, nullptr));
}

void TestPlace() {
  start_again::Place from;
  from.normal = {-1200, 40, 80, 760};
  from.maximized = true;
  std::vector<std::string> args = {"--tv", start_again::ToArgument(from),
                                   "kinolune://play/a"};
  start_again::Place to;
  Check(start_again::TakePlace(&args, &to), "the place is found");
  Check(::EqualRect(&from.normal, &to.normal) && to.maximized && !to.minimized,
        "the place is the same");
  Check(args.size() == 2 && args[1] == "kinolune://play/a",
        "the other arguments stay");
  Check(!start_again::TakePlace(&args, &to), "no place, no argument");
  args = {"--place=1,2,3"};
  Check(!start_again::TakePlace(&args, &to) && args.empty(),
        "a broken place is thrown away");
}

void TestCommandLine() {
  const std::vector<std::wstring> args = {L"kinolune://play/a b", L"",
                                          L"say \"hi\"", L"C:\\dir\\",
                                          L"a\\\\\"b"};
  const std::wstring line =
      start_again::CommandLine(L"C:\\Program Files\\Kinolune.exe", args);
  int count = 0;
  wchar_t** back = ::CommandLineToArgvW(line.c_str(), &count);
  bool same = back != nullptr && count == static_cast<int>(args.size()) + 1;
  for (size_t i = 0; same && i < args.size(); ++i) {
    same = args[i] == back[i + 1];
  }
  ::LocalFree(back);
  Check(same, "the arguments come back whole");
}

}  // namespace

int main() {
  TestPlace();
  TestCommandLine();

  WNDCLASS window_class{};
  window_class.lpfnWndProc = Proc;
  window_class.hInstance = ::GetModuleHandle(nullptr);
  window_class.lpszClassName = L"KinoluneGraphicsWatchTest";
  ::RegisterClass(&window_class);
  HWND window = ::CreateWindow(window_class.lpszClassName, L"", WS_POPUP, 0, 0,
                               10, 10, nullptr, nullptr, window_class.hInstance,
                               nullptr);

  ComPtr<ID3D12Device5> below;
  ComPtr<ID3D11Device> device;
  if (!Make(&below, &device)) {
    std::printf("FAIL no software card\n");
    return 1;
  }
  {
    GraphicsWatch watch(window, kLost, device.Get());
    Check(watch.watching(), "the device is watched");
    Run(300);
    Check(lost == 0, "quiet while it is there");
    below->RemoveDevice();
    Run(1000);
    Check(lost == 1, "told once when it is gone");
  }
  lost = 0;
  if (Make(&below, &device)) {
    { GraphicsWatch watch(window, kLost, device.Get()); }
    below->RemoveDevice();
    Run(300);
    Check(lost == 0, "nothing after the watch has ended");
  }
  {
    GraphicsWatch real(window, kLost);
    std::printf("     the real card: watched %d, works %d\n", real.watching(),
                GraphicsWatch::CardWorks());
  }
  std::printf("%s\n", failed == 0 ? "ALL OK" : "FAILED");
  return failed;
}
