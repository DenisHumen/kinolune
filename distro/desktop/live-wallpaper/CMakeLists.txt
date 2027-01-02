# SPDX-License-Identifier: MPL-2.0
# The C++ part of the live wallpaper (DIST-059): one decoder for several screens, what the
# graphics card decodes, which screens are off. QML can do none of it. Built in distro/Containerfile with the packages
# of the same Fedora release; the wallpaper works without it too, with less.
cmake_minimum_required(VERSION 3.22)
project(kinolune-livewallpaper LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
find_package(Qt6 REQUIRED COMPONENTS Qml Multimedia)
find_package(KF6Screen REQUIRED)
find_package(PkgConfig REQUIRED)
pkg_check_modules(VA REQUIRED IMPORTED_TARGET libva libva-drm)
qt_standard_project_setup(REQUIRES 6.8)
qt_add_qml_module(livewallpaper
    URI org.kinolune.livewallpaper
    VERSION 1.0
    PLUGIN_TARGET livewallpaper
    OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/qml/org/kinolune/livewallpaper
    SOURCES livewallpaper.h livewallpaper.cpp)
target_compile_options(livewallpaper PRIVATE -Wall -Wextra -Werror=return-type)
target_link_libraries(livewallpaper PRIVATE Qt6::Qml Qt6::Multimedia KF6::ScreenDpms PkgConfig::VA)
set(to lib64/qt6/qml/org/kinolune/livewallpaper)
install(TARGETS livewallpaper LIBRARY DESTINATION ${to})
install(FILES ${CMAKE_BINARY_DIR}/qml/org/kinolune/livewallpaper/qmldir
    ${CMAKE_BINARY_DIR}/qml/org/kinolune/livewallpaper/livewallpaper.qmltypes DESTINATION ${to})

# Two screens, one player. Run in distro/Containerfile.
enable_testing()
find_package(Qt6 REQUIRED COMPONENTS Test)
add_executable(livewallpaper_test livewallpaper_test.cpp livewallpaper.h livewallpaper.cpp)
set_target_properties(livewallpaper_test PROPERTIES AUTOMOC ON)
target_link_libraries(livewallpaper_test PRIVATE Qt6::Qml Qt6::Multimedia Qt6::Test KF6::ScreenDpms PkgConfig::VA)
add_test(NAME livewallpaper COMMAND livewallpaper_test)
set_tests_properties(livewallpaper PROPERTIES ENVIRONMENT QT_QPA_PLATFORM=offscreen)
