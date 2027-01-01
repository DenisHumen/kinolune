// SPDX-License-Identifier: MPL-2.0
#ifndef FLUTTER_PLUGIN_PA_UI_SOUNDS_PLUGIN_H_
#define FLUTTER_PLUGIN_PA_UI_SOUNDS_PLUGIN_H_

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>

#include <memory>

#include "sound_player.h"

namespace pa_ui_sounds {

// Channel `app.kinolune/ui_sounds`, as on Android, but with the files:
// - `load {sound: [bytes of a WAV, ...]}`;
// - `play {sound, variant}` -> true when something was played.
class PaUiSoundsPlugin : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar);

  PaUiSoundsPlugin() = default;
  ~PaUiSoundsPlugin() override = default;
  PaUiSoundsPlugin(const PaUiSoundsPlugin&) = delete;
  PaUiSoundsPlugin& operator=(const PaUiSoundsPlugin&) = delete;

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  SoundPlayer player_;
};

}  // namespace pa_ui_sounds

#endif  // FLUTTER_PLUGIN_PA_UI_SOUNDS_PLUGIN_H_
