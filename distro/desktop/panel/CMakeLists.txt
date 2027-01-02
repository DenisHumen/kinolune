# SPDX-License-Identifier: MPL-2.0
# The C++ part of the panel of Kinolune OS Desktop (DSN-079), four plugins:
#   org.kinolune.glass       QML module in plasmashell: draws the plates as one field, tells KWin
#                            what is under them, keeps the choice of the person.
#   kinolune_glass           effect of KWin: clear glass with bent edges under those plates.
#   org.kinolune.programs    QML module (programs/): badges, keys and menus of programs, files of the app.
#   kcm_kinolune_look        page of System Settings (settings/): view, glass, dark or light, wallpaper.
# Built in distro/Containerfile with the packages of the same Fedora release as the image. The
# panel works without either: then the plates are plain and solid.
cmake_minimum_required(VERSION 3.22)
project(kinolune-panel LANGUAGES C CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
list(APPEND CMAKE_AUTOMOC_MACRO_NAMES KWIN_EFFECT_FACTORY_SUPPORTED_ENABLED)
find_package(ECM REQUIRED NO_MODULE)
list(APPEND CMAKE_MODULE_PATH ${ECM_MODULE_PATH})
find_package(Qt6 6.10 REQUIRED COMPONENTS Core Gui GuiPrivate DBus Qml Quick ShaderTools Widgets)
qt_standard_project_setup(REQUIRES 6.10)
set(KDE_INSTALL_USE_QT_SYS_PATHS ON)
include(KDEInstallDirs6)
find_package(KF6CoreAddons REQUIRED)
find_package(KF6Config REQUIRED)
find_package(KF6WindowSystem REQUIRED)
find_package(KWin REQUIRED)
find_package(Wayland REQUIRED COMPONENTS Client Server)
find_package(PkgConfig REQUIRED)
pkg_check_modules(WaylandProtocols REQUIRED wayland-protocols)
pkg_get_variable(PROTOCOLS wayland-protocols pkgdatadir)
find_program(WAYLAND_SCANNER wayland-scanner REQUIRED)
add_compile_options(-Wall -Wextra $<$<COMPILE_LANGUAGE:CXX>:-Werror=return-type>)

set(GLASS_XML ${CMAKE_CURRENT_SOURCE_DIR}/kinolune-glass-v1.xml)
set(EFFECTS_XML ${PROTOCOLS}/staging/ext-background-effect/ext-background-effect-v1.xml)
function(scan what xml out)
    add_custom_command(OUTPUT ${out} COMMAND ${WAYLAND_SCANNER} ${what} ${xml} ${out} DEPENDS ${xml} VERBATIM)
endfunction()
scan(client-header ${GLASS_XML} ${CMAKE_BINARY_DIR}/kinolune-glass-client.h)
scan(server-header ${GLASS_XML} ${CMAKE_BINARY_DIR}/kinolune-glass-server.h)
scan(private-code ${GLASS_XML} ${CMAKE_BINARY_DIR}/kinolune-glass.c)
scan(client-header ${EFFECTS_XML} ${CMAKE_BINARY_DIR}/ext-background-effect-client.h)
scan(private-code ${EFFECTS_XML} ${CMAKE_BINARY_DIR}/ext-background-effect.c)

# One text of the field for both shaders.
file(READ field.glsl FIELD)
file(READ module/uniforms.glsl UNIFORMS)
foreach(shader module/plate.vert module/plate.frag effect/glass.frag)
    configure_file(${shader} ${CMAKE_BINARY_DIR}/${shader} @ONLY)
endforeach()
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS field.glsl module/uniforms.glsl)

qt_add_library(kinolune_panel_module SHARED)
qt_add_qml_module(kinolune_panel_module URI org.kinolune.glass VERSION 1.0 PLUGIN_TARGET kinolune_panel_module
    OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/org/kinolune/glass NO_GENERATE_EXTRA_QMLDIRS
    SOURCES module/platefield.cpp module/platefield.h module/settings.cpp module/settings.h)
target_sources(kinolune_panel_module PRIVATE module/compositor.cpp module/compositor.h
    ${CMAKE_BINARY_DIR}/kinolune-glass-client.h ${CMAKE_BINARY_DIR}/kinolune-glass.c
    ${CMAKE_BINARY_DIR}/ext-background-effect-client.h ${CMAKE_BINARY_DIR}/ext-background-effect.c)
target_include_directories(kinolune_panel_module PRIVATE ${CMAKE_BINARY_DIR} module)
qt_add_shaders(kinolune_panel_module plates BATCHABLE PREFIX /kinolune/glass BASE ${CMAKE_BINARY_DIR}/module
    GLSL "300 es,140" FILES ${CMAKE_BINARY_DIR}/module/plate.vert ${CMAKE_BINARY_DIR}/module/plate.frag)
target_link_libraries(kinolune_panel_module PRIVATE Qt6::GuiPrivate Qt6::DBus Qt6::Qml Qt6::Quick
    KF6::CoreAddons KF6::ConfigCore KF6::WindowSystem Wayland::Client)
install(TARGETS kinolune_panel_module LIBRARY DESTINATION ${KDE_INSTALL_QMLDIR}/org/kinolune/glass)
install(FILES ${CMAKE_BINARY_DIR}/org/kinolune/glass/qmldir ${CMAKE_BINARY_DIR}/org/kinolune/glass/kinolune_panel_module.qmltypes
    DESTINATION ${KDE_INSTALL_QMLDIR}/org/kinolune/glass)

add_library(kinolune_glass MODULE effect/glass.cpp effect/glass.h effect/main.cpp
    ${CMAKE_BINARY_DIR}/kinolune-glass-server.h ${CMAKE_BINARY_DIR}/kinolune-glass.c)
set_target_properties(kinolune_glass PROPERTIES PREFIX "")
target_include_directories(kinolune_glass PRIVATE ${CMAKE_BINARY_DIR} effect)
qt_add_resources(kinolune_glass shaders PREFIX /kinolune/effect BASE effect
    FILES effect/plain.vert effect/smaller.frag effect/larger.frag)
qt_add_resources(kinolune_glass glass PREFIX /kinolune/effect BASE ${CMAKE_BINARY_DIR}/effect
    FILES ${CMAKE_BINARY_DIR}/effect/glass.frag)
target_link_libraries(kinolune_glass PRIVATE KWin::kwin KF6::CoreAddons KF6::ConfigCore KF6::WindowSystem Wayland::Server)
install(TARGETS kinolune_glass DESTINATION ${KDE_INSTALL_PLUGINDIR}/kwin/effects/plugins)

# The shape without a screen. Run in distro/Containerfile.
enable_testing()
add_executable(field_test field_test.cpp)
target_link_libraries(field_test PRIVATE Qt6::Gui)
add_test(NAME field COMMAND field_test)
add_subdirectory(programs)
add_subdirectory(settings)
