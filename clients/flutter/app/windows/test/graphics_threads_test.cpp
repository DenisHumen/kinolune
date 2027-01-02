// SPDX-License-Identifier: MPL-2.0
//
// BUG-830: a device a module makes the way Flutter does (D3D11CreateDevice
// found with GetProcAddress) comes with the flag on a card of NVIDIA and as
// asked for on the software card; other functions are found as before.
//
// Not part of the app's build or of CI. From a "x64 Native Tools" prompt, in
// clients/flutter/app/windows:
//
//   cl /nologo /std:c++17 /EHsc /W4 /WX /DUNICODE /D_UNICODE /DNOMINMAX ^
//     /I runner test\graphics_threads_test.cpp runner\graphics_threads.cpp ^
//     d3d11.lib dxgi.lib /Fe:%TEMP%\graphics_threads_test.exe

#include "graphics_threads.h"

#include <d3d11.h>
#include <dxgi.h>
#include <wrl/client.h>

#include <cstdio>

using Microsoft::WRL::ComPtr;

namespace {

int failed = 0;

void Check(bool ok, const char* what) {
  std::printf("%s %s\n", ok ? "ok  " : "FAIL", what);
  failed += ok ? 0 : 1;
}

PFN_D3D11_CREATE_DEVICE Find() {
  return reinterpret_cast<PFN_D3D11_CREATE_DEVICE>(
      reinterpret_cast<void*>(::GetProcAddress(::LoadLibraryW(L"d3d11.dll"),
                                               "D3D11CreateDevice")));
}

// The flags a device of |type| has in the end; -1 without one.
long long FlagsOf(D3D_DRIVER_TYPE type) {
  ComPtr<ID3D11Device> device;
  const HRESULT made =
      Find()(nullptr, type, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr,
             0, D3D11_SDK_VERSION, &device, nullptr, nullptr);
  return SUCCEEDED(made) ? static_cast<long long>(device->GetCreationFlags())
                         : -1;
}

UINT FirstVendor() {
  ComPtr<IDXGIFactory1> factory;
  ComPtr<IDXGIAdapter> card;
  DXGI_ADAPTER_DESC about{};
  if (FAILED(::CreateDXGIFactory1(IID_PPV_ARGS(&factory))) ||
      FAILED(factory->EnumAdapters(0, &card)) ||
      FAILED(card->GetDesc(&about))) {
    return 0;
  }
  return about.VendorId;
}

}  // namespace

int main() {
  constexpr long long kAsked = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
  constexpr long long kFlag =
      D3D11_CREATE_DEVICE_PREVENT_INTERNAL_THREADING_OPTIMIZATIONS;
  const HMODULE kernel = ::GetModuleHandleW(L"kernel32.dll");
  const FARPROC sleep = ::GetProcAddress(kernel, "Sleep");
  Check(FlagsOf(D3D_DRIVER_TYPE_HARDWARE) == kAsked, "as asked for before");

  Check(graphics_threads::KeepDriverOnOneThread(::GetModuleHandleW(nullptr)),
        "the module looks for functions in the usual way");
  Check(!graphics_threads::KeepDriverOnOneThread(::GetModuleHandleW(nullptr)),
        "once is enough");
  const bool nvidia = FirstVendor() == 0x10DE;
  Check(FlagsOf(D3D_DRIVER_TYPE_HARDWARE) == (nvidia ? kAsked | kFlag : kAsked),
        nvidia ? "NVIDIA: with the flag" : "another card: as asked for");
  Check(FlagsOf(D3D_DRIVER_TYPE_WARP) == kAsked, "the software card: as asked");
  Check(::GetProcAddress(kernel, "Sleep") == sleep, "other functions as before");
  Check(::GetProcAddress(kernel, "NoSuchThing") == nullptr, "and what is not");
  return failed;
}
