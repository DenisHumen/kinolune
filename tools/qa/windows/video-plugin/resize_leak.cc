// SPDX-License-Identifier: MPL-2.0
//
// The app's own ANGLESurfaceManager without a window, given 600 sizes one
// after another as a drag of the window edge does. Exit code 1 when the
// private memory of the process grew by more than 200 MB.
#include "angle_surface_manager.h"

#include <dxgi1_4.h>
#include <psapi.h>

#include <cstdio>
#include <iostream>
#include <memory>

#pragma comment(lib, "psapi.lib")
#pragma comment(lib, "dxgi.lib")

static unsigned long long Say(const char* what) {
  using Microsoft::WRL::ComPtr;
  PROCESS_MEMORY_COUNTERS_EX m{sizeof(m)};
  GetProcessMemoryInfo(GetCurrentProcess(), (PROCESS_MEMORY_COUNTERS*)&m,
                       sizeof(m));
  DWORD h = 0;
  GetProcessHandleCount(GetCurrentProcess(), &h);
  ComPtr<IDXGIFactory1> factory;
  ComPtr<IDXGIAdapter1> adapter;
  ComPtr<IDXGIAdapter3> adapter3;
  DXGI_QUERY_VIDEO_MEMORY_INFO v{};
  if (SUCCEEDED(CreateDXGIFactory1(IID_PPV_ARGS(&factory))) &&
      SUCCEEDED(factory->EnumAdapters1(0, &adapter)) &&
      SUCCEEDED(adapter.As(&adapter3))) {
    adapter3->QueryVideoMemoryInfo(0, DXGI_MEMORY_SEGMENT_GROUP_LOCAL, &v);
  }
  const unsigned long long mb = m.PrivateUsage >> 20;
  fprintf(stderr, "%-14s private %5llu MB, video memory %5llu MB, handles %lu\n",
          what, mb, (unsigned long long)(v.CurrentUsage >> 20), h);
  return mb;
}

int main() {
  auto surface = std::make_unique<ANGLESurfaceManager>(1084, 610);
  auto draw = [&] {
    surface->Draw([] {
      glClearColor(.2f, .4f, .6f, 1);
      glClear(GL_COLOR_BUFFER_BIT);
    });
    surface->Read();
  };
  draw();
  const auto start = Say("start");
  for (int n = 1; n <= 600; n++) {
    const int i = (n - 1) % 50, k = i < 25 ? i + 1 : 49 - i;
    const int width = 1084 - k * 14;
    surface->SetSize(width, width * 9 / 16);
    draw();
    draw();
    if (n % 150 == 0) {
      char b[32];
      sprintf_s(b, "%d sizes", n);
      Say(b);
    }
    Sleep(4);
  }
  Sleep(2000);
  const auto end = Say("2 s later");
  surface.reset();
  Sleep(1000);
  Say("player closed");
  return end > start + 200 ? 1 : 0;
}
