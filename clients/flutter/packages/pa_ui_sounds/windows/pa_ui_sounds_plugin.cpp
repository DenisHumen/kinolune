// SPDX-License-Identifier: MPL-2.0
#include "pa_ui_sounds_plugin.h"

#include <flutter/standard_method_codec.h>

#include <string>
#include <utility>
#include <variant>
#include <vector>

namespace pa_ui_sounds {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

// static
void PaUiSoundsPlugin::RegisterWithRegistrar(
    flutter::PluginRegistrarWindows* registrar) {
  auto plugin = std::make_unique<PaUiSoundsPlugin>();
  plugin->channel_ =
      std::make_unique<flutter::MethodChannel<EncodableValue>>(
          registrar->messenger(), "app.kinolune/ui_sounds",
          &flutter::StandardMethodCodec::GetInstance());
  plugin->channel_->SetMethodCallHandler(
      [p = plugin.get()](const auto& call, auto result) {
        p->HandleMethodCall(call, std::move(result));
      });
  registrar->AddPlugin(std::move(plugin));
}

void PaUiSoundsPlugin::HandleMethodCall(
    const flutter::MethodCall<EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  const auto* args = std::get_if<EncodableMap>(call.arguments());
  if (call.method_name() == "load") {
    if (!args) {
      result->Error("bad-args", "load needs {sound: [bytes]}");
      return;
    }
    bool any = false;
    for (const auto& [key, value] : *args) {
      const auto* name = std::get_if<std::string>(&key);
      const auto* files = std::get_if<EncodableList>(&value);
      if (!name || !files) continue;
      for (const auto& file : *files) {
        if (const auto* bytes = std::get_if<std::vector<uint8_t>>(&file)) {
          any = player_.Add(*name, *bytes) || any;
        }
      }
    }
    // Opening the device takes a few frames: not with the first sound.
    if (any) player_.Warm();
    result->Success(EncodableValue(any));
    return;
  }
  if (call.method_name() == "play") {
    std::string sound;
    int variant = 0;
    if (args) {
      if (auto it = args->find(EncodableValue("sound")); it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) sound = *s;
      }
      if (auto it = args->find(EncodableValue("variant")); it != args->end()) {
        if (const auto* v = std::get_if<int32_t>(&it->second)) variant = *v;
      }
    }
    result->Success(EncodableValue(player_.Play(sound, variant)));
    return;
  }
  result->NotImplemented();
}

}  // namespace pa_ui_sounds
