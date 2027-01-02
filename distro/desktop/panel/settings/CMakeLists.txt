# SPDX-License-Identifier: MPL-2.0
# The page "Kinolune look" of System Settings (DSN-079): view of the panel, glass, dark or light,
# wallpaper. ui/ goes into the plugin; the small pictures come from the module org.kinolune.panel.
find_package(KF6KCMUtils REQUIRED)
set(BUILD_SHARED_LIBS ON) # or KDE makes it a part of a program and installs nothing
set(CMAKE_LIBRARY_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/bin)
set(CMAKE_SHARED_MODULE_PREFIX "") # its name is the name of the file
kcmutils_add_qml_kcm(kcm_kinolune_look SOURCES lookpage.cpp lookpage.h)
target_link_libraries(kcm_kinolune_look PRIVATE Qt6::DBus Qt6::Quick KF6::CoreAddons KF6::ConfigCore KF6::KCMUtilsQuick)
