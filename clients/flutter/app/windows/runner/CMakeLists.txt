cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "audio_formats.cpp"
  "display_mode.cpp"
  "display_wake.cpp"
  "displays.cpp"
  "flutter_window.cpp"
  "graphics_threads.cpp"
  "graphics_watch.cpp"
  "main.cpp"
  "mini_window.cpp"
  "start_again.cpp"
  "utils.cpp"
  "video_window.cpp"
  "waiting_cover.cpp"
  "win32_window.cpp"
  "window_memory.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib")
# PLAY-DSK-003: whether the monitor shows HDR.
target_link_libraries(${BINARY_NAME} PRIVATE "dxgi.lib")
# BUG-427: whether the graphics device was taken away.
target_link_libraries(${BINARY_NAME} PRIVATE "d3d11.lib")
# BUG-403: WTSRegisterSessionNotification (the session is unlocked).
target_link_libraries(${BINARY_NAME} PRIVATE "wtsapi32.lib")
# DSN-031: RegGetValueW (the system "Transparency effects" switch).
target_link_libraries(${BINARY_NAME} PRIVATE "advapi32.lib")
# PLAY-DSK-004: CoCreateInstance (what the audio device takes).
target_link_libraries(${BINARY_NAME} PRIVATE "ole32.lib")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# PLAY-DSK-006: the Windows media panel. A target of its own: C++/WinRT needs
# C++ exceptions, which the standard settings turn off.
# BUG-161: C++20, so that the WinRT headers use <coroutine>: in C++17 they take
# <experimental/coroutine>, which MSVC 14.52 refuses (STL1011).
add_library(kinolune_system_media STATIC "system_media.cpp")
target_compile_features(kinolune_system_media PRIVATE cxx_std_20)
target_compile_options(kinolune_system_media PRIVATE /W4 /EHsc)
target_compile_definitions(kinolune_system_media PRIVATE
  NOMINMAX UNICODE _UNICODE)
target_link_libraries(kinolune_system_media PUBLIC
  "runtimeobject.lib" "ole32.lib" "oleaut32.lib")
target_link_libraries(${BINARY_NAME} PRIVATE kinolune_system_media)

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)
