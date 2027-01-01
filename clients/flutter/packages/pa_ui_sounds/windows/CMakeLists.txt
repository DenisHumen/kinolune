# SPDX-License-Identifier: MPL-2.0
cmake_minimum_required(VERSION 3.14)

set(PROJECT_NAME "pa_ui_sounds")
project(${PROJECT_NAME} LANGUAGES CXX)

cmake_policy(VERSION 3.14...3.25)

# The generated plugin list of the app uses this name.
set(PLUGIN_NAME "pa_ui_sounds_plugin")

add_library(${PLUGIN_NAME} SHARED
  "include/pa_ui_sounds/pa_ui_sounds_plugin_c_api.h"
  "pa_ui_sounds_plugin_c_api.cpp"
  "pa_ui_sounds_plugin.cpp"
  "pa_ui_sounds_plugin.h"
  "sound_player.cpp"
  "sound_player.h"
)

apply_standard_settings(${PLUGIN_NAME})
set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin
  xaudio2)

set(pa_ui_sounds_bundled_libraries "" PARENT_SCOPE)
