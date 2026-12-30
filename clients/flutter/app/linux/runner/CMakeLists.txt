cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "main.cc"
  "display_window.cc"
  "linux_gpu.cc"
  "mini_window.cc"
  "my_application.cc"
  "twitch_webview.cc"
  "video_window.cc"
  "window_presence.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)
# TWI-029: WebKitGTK is opened at run time (twitch_webview.cc).
target_link_libraries(${BINARY_NAME} PRIVATE ${CMAKE_DL_LIBS})

# PLAY-DSK-003: Wayland for video_window.cc. wayland-scanner comes with the
# Wayland headers GTK needs; the protocols are MIT (wayland-protocols).
enable_language(C)
foreach(PROTOCOL color-management-v1 viewporter)
  set(XML "${CMAKE_CURRENT_SOURCE_DIR}/protocols/${PROTOCOL}.xml")
  set(HEADER "${CMAKE_CURRENT_BINARY_DIR}/${PROTOCOL}-client-protocol.h")
  set(CODE "${CMAKE_CURRENT_BINARY_DIR}/${PROTOCOL}-protocol.c")
  add_custom_command(
    OUTPUT "${HEADER}" "${CODE}"
    COMMAND "${WAYLAND_SCANNER}" client-header "${XML}" "${HEADER}"
    COMMAND "${WAYLAND_SCANNER}" private-code "${XML}" "${CODE}"
    DEPENDS "${XML}" VERBATIM)
  target_sources(${BINARY_NAME} PRIVATE "${HEADER}" "${CODE}")
endforeach()
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::WAYLAND)

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
