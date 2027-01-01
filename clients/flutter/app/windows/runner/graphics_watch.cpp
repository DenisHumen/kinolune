// SPDX-License-Identifier: MPL-2.0
#include "graphics_watch.h"

namespace {

Microsoft::WRL::ComPtr<ID3D11Device> MakeDevice() {
  Microsoft::WRL::ComPtr<ID3D11Device> device;
  // It never draws: no threads of its own.
  const HRESULT made = D3D11CreateDevice(
      nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr,
      D3D11_CREATE_DEVICE_PREVENT_INTERNAL_THREADING_OPTIMIZATIONS, nullptr, 0,
      D3D11_SDK_VERSION, &device, nullptr, nullptr);
  return SUCCEEDED(made) ? device : nullptr;
}

}  // namespace

GraphicsWatch::GraphicsWatch(HWND window, UINT message, ID3D11Device* device)
    : window_(window), message_(message) {
  Microsoft::WRL::ComPtr<ID3D11Device> held = device;
  if (held == nullptr) {
    held = MakeDevice();
  }
  if (held == nullptr || FAILED(held.As(&device_))) {
    return;
  }
  event_ = ::CreateEvent(nullptr, TRUE, FALSE, nullptr);
  if (event_ == nullptr ||
      FAILED(device_->RegisterDeviceRemovedEvent(event_, &cookie_))) {
    return;
  }
  if (!::RegisterWaitForSingleObject(&wait_, event_, Gone, this, INFINITE,
                                     WT_EXECUTEONLYONCE)) {
    wait_ = nullptr;
  }
}

GraphicsWatch::~GraphicsWatch() {
  if (wait_ != nullptr) {
    // Until a running Gone has returned.
    ::UnregisterWaitEx(wait_, INVALID_HANDLE_VALUE);
  }
  if (device_ != nullptr && cookie_ != 0) {
    device_->UnregisterDeviceRemoved(cookie_);
  }
  if (event_ != nullptr) {
    ::CloseHandle(event_);
  }
}

// static
void CALLBACK GraphicsWatch::Gone(void* context, BOOLEAN /*timed_out*/) {
  const auto* self = static_cast<GraphicsWatch*>(context);
  ::PostMessage(self->window_, self->message_, 0, 0);
}

// static
bool GraphicsWatch::CardWorks() {
  const auto device = MakeDevice();
  return device != nullptr && device->GetDeviceRemovedReason() == S_OK;
}
