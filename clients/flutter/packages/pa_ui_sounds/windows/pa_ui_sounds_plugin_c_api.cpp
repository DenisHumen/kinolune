// SPDX-License-Identifier: MPL-2.0
#include "include/pa_ui_sounds/pa_ui_sounds_plugin_c_api.h"

#include <flutter/plugin_registrar_windows.h>

#include "pa_ui_sounds_plugin.h"

void PaUiSoundsPluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  pa_ui_sounds::PaUiSoundsPlugin::RegisterWithRegistrar(
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar));
}
