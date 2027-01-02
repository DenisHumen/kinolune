// SPDX-License-Identifier: MPL-2.0
#include "graphics_threads.h"

#include <d3d11.h>
#include <dxgi.h>
#include <wrl/client.h>

#include <cstring>

namespace graphics_threads {
namespace {

constexpr UINT kNvidia = 0x10DE;

decltype(&::GetProcAddress) real_get_proc_address = nullptr;
PFN_D3D11_CREATE_DEVICE real_create_device = nullptr;

// The card the device is made on: |adapter|, or the first one without it.
bool OnNvidia(IDXGIAdapter* adapter) {
  Microsoft::WRL::ComPtr<IDXGIAdapter> card = adapter;
  if (card == nullptr) {
    Microsoft::WRL::ComPtr<IDXGIFactory1> factory;
    if (FAILED(::CreateDXGIFactory1(IID_PPV_ARGS(&factory))) ||
        FAILED(factory->EnumAdapters(0, &card))) {
      return false;
    }
  }
  DXGI_ADAPTER_DESC about{};
  return SUCCEEDED(card->GetDesc(&about)) && about.VendorId == kNvidia;
}

HRESULT WINAPI CreateDevice(IDXGIAdapter* adapter, D3D_DRIVER_TYPE type,
                            HMODULE software, UINT flags,
                            const D3D_FEATURE_LEVEL* levels, UINT level_count,
                            UINT sdk, ID3D11Device** device,
                            D3D_FEATURE_LEVEL* level,
                            ID3D11DeviceContext** context) {
  const bool hardware =
      type == D3D_DRIVER_TYPE_HARDWARE || type == D3D_DRIVER_TYPE_UNKNOWN;
  if (hardware && OnNvidia(adapter)) {
    const HRESULT made = real_create_device(
        adapter, type, software,
        flags | D3D11_CREATE_DEVICE_PREVENT_INTERNAL_THREADING_OPTIMIZATIONS,
        levels, level_count, sdk, device, level, context);
    if (SUCCEEDED(made)) {
      return made;
    }
  }
  return real_create_device(adapter, type, software, flags, levels, level_count,
                            sdk, device, level, context);
}

FARPROC WINAPI GetProc(HMODULE module, LPCSTR name) {
  const FARPROC found = real_get_proc_address(module, name);
  // A small number in place of a name is an ordinal.
  if (found != nullptr && !IS_INTRESOURCE(name) &&
      ::strcmp(name, "D3D11CreateDevice") == 0) {
    real_create_device = reinterpret_cast<PFN_D3D11_CREATE_DEVICE>(
        reinterpret_cast<void*>(found));
    return reinterpret_cast<FARPROC>(reinterpret_cast<void*>(&CreateDevice));
  }
  return found;
}

template <typename T>
T* At(HMODULE module, DWORD offset) {
  return reinterpret_cast<T*>(reinterpret_cast<BYTE*>(module) + offset);
}

}  // namespace

bool KeepDriverOnOneThread(HMODULE module) {
  if (module == nullptr || real_get_proc_address != nullptr) {
    return false;
  }
  const auto* dos = At<IMAGE_DOS_HEADER>(module, 0);
  if (dos->e_magic != IMAGE_DOS_SIGNATURE) {
    return false;
  }
  const auto* headers =
      At<IMAGE_NT_HEADERS>(module, static_cast<DWORD>(dos->e_lfanew));
  const IMAGE_DATA_DIRECTORY& imports =
      headers->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
  if (headers->Signature != IMAGE_NT_SIGNATURE || imports.Size == 0) {
    return false;
  }
  for (const auto* from =
           At<IMAGE_IMPORT_DESCRIPTOR>(module, imports.VirtualAddress);
       from->Name != 0; ++from) {
    if (from->OriginalFirstThunk == 0) {
      continue;
    }
    const auto* name = At<IMAGE_THUNK_DATA>(module, from->OriginalFirstThunk);
    auto* slot = At<IMAGE_THUNK_DATA>(module, from->FirstThunk);
    for (; name->u1.AddressOfData != 0; ++name, ++slot) {
      if (IMAGE_SNAP_BY_ORDINAL(name->u1.Ordinal)) {
        continue;
      }
      const auto* import = At<IMAGE_IMPORT_BY_NAME>(
          module, static_cast<DWORD>(name->u1.AddressOfData));
      if (::strcmp(import->Name, "GetProcAddress") != 0) {
        continue;
      }
      DWORD access = 0;
      if (!::VirtualProtect(&slot->u1.Function, sizeof(slot->u1.Function),
                            PAGE_READWRITE, &access)) {
        return false;
      }
      real_get_proc_address = reinterpret_cast<decltype(&::GetProcAddress)>(
          slot->u1.Function);
      slot->u1.Function = reinterpret_cast<ULONGLONG>(&GetProc);
      ::VirtualProtect(&slot->u1.Function, sizeof(slot->u1.Function), access,
                       &access);
      return true;
    }
  }
  return false;
}

}  // namespace graphics_threads
