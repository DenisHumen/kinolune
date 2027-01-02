# SPDX-License-Identifier: MPL-2.0
# Window frame of Kinolune OS Desktop (DSN-023). A KWin decoration is a Qt
# plugin, which only C++ can make. Built in distro/Containerfile with the
# packages of the same Fedora release, so it always matches the KWin there.
cmake_minimum_required(VERSION 3.22)
project(kinolune-decoration LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
find_package(ECM REQUIRED NO_MODULE)
list(APPEND CMAKE_MODULE_PATH ${ECM_MODULE_PATH})
find_package(Qt6 REQUIRED COMPONENTS Core Gui)
set(KDE_INSTALL_USE_QT_SYS_PATHS ON)
include(KDEInstallDirs6)
find_package(KF6CoreAddons REQUIRED)
find_package(KDecoration3 REQUIRED)
add_library(kinolune_decoration MODULE decoration.cpp)
set_target_properties(kinolune_decoration PROPERTIES PREFIX "" OUTPUT_NAME org.kinolune.decoration)
target_compile_options(kinolune_decoration PRIVATE -Wall -Wextra -Werror=return-type)
target_link_libraries(kinolune_decoration PRIVATE Qt6::Gui KF6::CoreAddons KDecoration3::KDecoration)
install(TARGETS kinolune_decoration DESTINATION ${KDE_INSTALL_PLUGINDIR}/org.kde.kdecoration3)

# What the pointer hits, without a compositor. Run in distro/Containerfile.
enable_testing()
add_executable(decoration_test decoration_test.cpp)
target_link_libraries(decoration_test PRIVATE Qt6::Gui KF6::CoreAddons KDecoration3::KDecoration KDecoration3::KDecoration3Private)
add_test(NAME decoration COMMAND decoration_test $<TARGET_FILE:kinolune_decoration>)
set_tests_properties(decoration PROPERTIES ENVIRONMENT QT_QPA_PLATFORM=offscreen)
