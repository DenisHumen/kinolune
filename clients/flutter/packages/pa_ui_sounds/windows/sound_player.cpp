// SPDX-License-Identifier: MPL-2.0
#include "sound_player.h"

#include <cstring>

namespace pa_ui_sounds {

namespace {

constexpr DWORD kRate = 44100;

// Longer than the longest sound.
constexpr UINT kQuietMs = 1500;

// Timers without a window are told apart by their number only.
std::map<UINT_PTR, SoundPlayer*>& Timers() {
  static std::map<UINT_PTR, SoundPlayer*> timers;
  return timers;
}

uint32_t Read(const std::vector<uint8_t>& b, size_t at, size_t bytes) {
  uint32_t v = 0;
  for (size_t i = 0; i < bytes; i++) {
    v |= static_cast<uint32_t>(b[at + i]) << (8 * i);
  }
  return v;
}

}  // namespace

SoundPlayer::~SoundPlayer() {
  if (timer_) {
    KillTimer(nullptr, timer_);
    Timers().erase(timer_);
  }
  Close();
}

bool SoundPlayer::Add(const std::string& sound,
                      const std::vector<uint8_t>& wav) {
  if (wav.size() < 12 || std::memcmp(wav.data(), "RIFF", 4) != 0 ||
      std::memcmp(wav.data() + 8, "WAVE", 4) != 0) {
    return false;
  }
  bool known = false;
  for (size_t at = 12; at + 8 <= wav.size();) {
    const size_t size = Read(wav, at + 4, 4);
    const size_t body = at + 8;
    if (size > wav.size() - body) return false;
    if (std::memcmp(wav.data() + at, "fmt ", 4) == 0 && size >= 16) {
      known = Read(wav, body, 2) == WAVE_FORMAT_PCM &&
              Read(wav, body + 2, 2) == 1 && Read(wav, body + 4, 4) == kRate &&
              Read(wav, body + 14, 2) == 16;
    } else if (std::memcmp(wav.data() + at, "data", 4) == 0) {
      const size_t whole = size & ~static_cast<size_t>(1);
      if (!known || whole == 0) return false;
      sounds_[sound].emplace_back(wav.begin() + body,
                                  wav.begin() + body + whole);
      return true;
    }
    at = body + size + (size & 1);
  }
  return false;
}

bool SoundPlayer::Open() {
  if (lost_.exchange(false)) Close();
  if (engine_) return true;
  if (FAILED(XAudio2Create(&engine_, 0, XAUDIO2_DEFAULT_PROCESSOR))) {
    engine_ = nullptr;
    return false;
  }
  engine_->RegisterForCallbacks(this);
  running_ = true;
  WAVEFORMATEX format = {};
  format.wFormatTag = WAVE_FORMAT_PCM;
  format.nChannels = 1;
  format.nSamplesPerSec = kRate;
  format.wBitsPerSample = 16;
  format.nBlockAlign = 2;
  format.nAvgBytesPerSec = kRate * 2;
  // The device of the system, and the next one when it changes. The category
  // lets the system treat them as sounds of an interface.
  bool ok = SUCCEEDED(engine_->CreateMasteringVoice(
      &out_, XAUDIO2_DEFAULT_CHANNELS, XAUDIO2_DEFAULT_SAMPLERATE, 0, nullptr,
      nullptr, AudioCategory_SoundEffects));
  for (int i = 0; ok && i < kVoices; i++) {
    ok = SUCCEEDED(engine_->CreateSourceVoice(&voices_[i], &format,
                                              XAUDIO2_VOICE_NOPITCH));
  }
  if (!ok) Close();
  return ok;
}

void SoundPlayer::Close() {
  for (auto& voice : voices_) {
    if (voice) voice->DestroyVoice();
    voice = nullptr;
  }
  if (out_) out_->DestroyVoice();
  out_ = nullptr;
  if (engine_) {
    engine_->UnregisterForCallbacks(this);
    engine_->Release();
  }
  engine_ = nullptr;
  running_ = false;
}

bool SoundPlayer::Play(const std::string& sound, int variant) {
  const auto it = sounds_.find(sound);
  if (it == sounds_.end() || variant < 0 ||
      static_cast<size_t>(variant) >= it->second.size()) {
    return false;
  }
  if (!Open()) return false;
  if (!running_ && FAILED(engine_->StartEngine())) {
    Close();
    return false;
  }
  running_ = true;
  const auto& samples = it->second[variant];
  IXAudio2SourceVoice* voice = voices_[next_];
  next_ = (next_ + 1) % kVoices;
  voice->Stop();
  voice->FlushSourceBuffers();
  XAUDIO2_BUFFER buffer = {};
  buffer.Flags = XAUDIO2_END_OF_STREAM;
  buffer.AudioBytes = static_cast<UINT32>(samples.size());
  buffer.pAudioData = samples.data();
  const bool ok = SUCCEEDED(voice->SubmitSourceBuffer(&buffer)) &&
                  SUCCEEDED(voice->Start());
  SleepLater();
  return ok;
}

void SoundPlayer::Warm() {
  if (Open()) SleepLater();
}

void SoundPlayer::SleepLater() {
  if (timer_) {
    KillTimer(nullptr, timer_);
    Timers().erase(timer_);
  }
  timer_ = SetTimer(nullptr, 0, kQuietMs, OnQuiet);
  if (timer_) Timers()[timer_] = this;
}

// static
void CALLBACK SoundPlayer::OnQuiet(HWND, UINT, UINT_PTR id, DWORD) {
  KillTimer(nullptr, id);
  const auto it = Timers().find(id);
  if (it == Timers().end()) return;
  SoundPlayer* player = it->second;
  Timers().erase(it);
  player->timer_ = 0;
  if (player->engine_ && player->running_) player->engine_->StopEngine();
  player->running_ = false;
}

}  // namespace pa_ui_sounds
