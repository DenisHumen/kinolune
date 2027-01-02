// SPDX-License-Identifier: MPL-2.0
//
// Short sounds with XAudio2, a part of Windows 10 and 11 (DSN-073). Everything
// here runs on the platform thread. The device is opened with the files
// and stopped a moment after the last one: an open stream keeps the computer
// awake. Without a device there is silence, and the next sound tries again.
#ifndef FLUTTER_PLUGIN_PA_UI_SOUNDS_SOUND_PLAYER_H_
#define FLUTTER_PLUGIN_PA_UI_SOUNDS_SOUND_PLAYER_H_

#include <windows.h>
#include <xaudio2.h>

#include <atomic>
#include <cstdint>
#include <map>
#include <string>
#include <vector>

namespace pa_ui_sounds {

class SoundPlayer : public IXAudio2EngineCallback {
 public:
  SoundPlayer() = default;
  ~SoundPlayer();
  SoundPlayer(const SoundPlayer&) = delete;
  SoundPlayer& operator=(const SoundPlayer&) = delete;

  // Keeps one more variant of [sound]: a WAV of 16-bit mono PCM at 44.1 kHz,
  // what design/sounds/generate.py writes. False for anything else.
  bool Add(const std::string& sound, const std::vector<uint8_t>& wav);

  bool Play(const std::string& sound, int variant);

  // Opens the device ahead of the first sound.
  void Warm();

  // IXAudio2EngineCallback, from a thread of the engine.
  void STDMETHODCALLTYPE OnProcessingPassStart() override {}
  void STDMETHODCALLTYPE OnProcessingPassEnd() override {}
  void STDMETHODCALLTYPE OnCriticalError(HRESULT) override { lost_ = true; }

 private:
  static constexpr int kVoices = 4;

  bool Open();
  void Close();
  void SleepLater();
  static void CALLBACK OnQuiet(HWND, UINT, UINT_PTR id, DWORD);

  // The samples. A sound that plays points into them: they stay while the
  // player does.
  std::map<std::string, std::vector<std::vector<uint8_t>>> sounds_;

  IXAudio2* engine_ = nullptr;
  IXAudio2MasteringVoice* out_ = nullptr;
  IXAudio2SourceVoice* voices_[kVoices] = {};
  int next_ = 0;
  bool running_ = false;
  UINT_PTR timer_ = 0;

  // The device is gone.
  std::atomic<bool> lost_{false};
};

}  // namespace pa_ui_sounds

#endif  // FLUTTER_PLUGIN_PA_UI_SOUNDS_SOUND_PLAYER_H_
