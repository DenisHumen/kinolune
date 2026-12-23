// SPDX-License-Identifier: MPL-2.0
#include "audio_formats.h"

#include <windows.h>

#include <audioclient.h>
#include <mmdeviceapi.h>
#include <mmreg.h>
#include <wrl/client.h>

namespace {

using Microsoft::WRL::ComPtr;

// KSDATAFORMAT_SUBTYPE_IEC61937_*: written out so that no library with the
// identifiers is needed.
constexpr GUID Iec61937(unsigned long code, unsigned short family) {
  return {code, family, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};
}

struct Format {
  const char* name;
  GUID subtype;
  DWORD rate;
  WORD channels;
  DWORD mask;
};

constexpr DWORD kStereo = SPEAKER_FRONT_LEFT | SPEAKER_FRONT_RIGHT;
constexpr DWORD k71 = kStereo | SPEAKER_FRONT_CENTER | SPEAKER_LOW_FREQUENCY |
                      SPEAKER_BACK_LEFT | SPEAKER_BACK_RIGHT |
                      SPEAKER_SIDE_LEFT | SPEAKER_SIDE_RIGHT;

// The carriers libmpv opens for each codec.
constexpr Format kFormats[] = {
    {"ac3", Iec61937(0x92, 0x0000), 48000, 2, kStereo},
    {"eac3", Iec61937(0x0a, 0x0cea), 192000, 2, kStereo},
    {"dts", Iec61937(0x08, 0x0000), 48000, 2, kStereo},
    {"dts-hd", Iec61937(0x0b, 0x0cea), 192000, 8, k71},
    {"truehd", Iec61937(0x0c, 0x0cea), 192000, 8, k71},
};

bool Takes(IAudioClient* client, const Format& format) {
  WAVEFORMATEXTENSIBLE wave = {};
  wave.Format.wFormatTag = WAVE_FORMAT_EXTENSIBLE;
  wave.Format.nChannels = format.channels;
  wave.Format.nSamplesPerSec = format.rate;
  wave.Format.wBitsPerSample = 16;
  wave.Format.nBlockAlign = static_cast<WORD>(format.channels * 2);
  wave.Format.nAvgBytesPerSec = format.rate * wave.Format.nBlockAlign;
  wave.Format.cbSize = sizeof(wave) - sizeof(wave.Format);
  wave.Samples.wValidBitsPerSample = 16;
  wave.dwChannelMask = format.mask;
  wave.SubFormat = format.subtype;
  return client->IsFormatSupported(AUDCLNT_SHAREMODE_EXCLUSIVE, &wave.Format,
                                   nullptr) == S_OK;
}

}  // namespace

std::string PassthroughFormats() {
  ComPtr<IMMDeviceEnumerator> devices;
  ComPtr<IMMDevice> device;
  ComPtr<IAudioClient> client;
  if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                              CLSCTX_ALL, IID_PPV_ARGS(&devices))) ||
      // The device libmpv plays to.
      FAILED(devices->GetDefaultAudioEndpoint(eRender, eMultimedia,
                                              &device)) ||
      FAILED(device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                              &client))) {
    return std::string();
  }
  std::string names;
  for (const Format& format : kFormats) {
    if (Takes(client.Get(), format)) {
      names += names.empty() ? "" : ",";
      names += format.name;
    }
  }
  return names;
}
