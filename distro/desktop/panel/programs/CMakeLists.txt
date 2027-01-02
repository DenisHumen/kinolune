# SPDX-License-Identifier: MPL-2.0
# org.kinolune.programs: what the blocks "programs" and "film" of the panel cannot ask from QML
# (DSN-078). Both work without it, with less: see distro/desktop/README.md.
find_package(KF6GlobalAccel REQUIRED)
find_package(KF6KIO REQUIRED)
find_package(KF6Service REQUIRED)
find_package(PlasmaActivitiesStats REQUIRED)
qt_add_library(kinolune_programs_module SHARED)
qt_add_qml_module(kinolune_programs_module URI org.kinolune.programs VERSION 1.0 PLUGIN_TARGET kinolune_programs_module
    OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/org/kinolune/programs NO_GENERATE_EXTRA_QMLDIRS
    SOURCES badges.cpp badges.h programinfo.cpp programinfo.h programkeys.cpp programkeys.h statefile.cpp statefile.h)
target_link_libraries(kinolune_programs_module PRIVATE Qt6::DBus Qt6::Gui Qt6::Qml Qt6::Widgets
    KF6::GlobalAccel KF6::KIOCore KF6::KIOGui KF6::KIOWidgets KF6::Service Plasma::ActivitiesStats)
install(TARGETS kinolune_programs_module LIBRARY DESTINATION ${KDE_INSTALL_QMLDIR}/org/kinolune/programs)
install(FILES ${CMAKE_BINARY_DIR}/org/kinolune/programs/qmldir ${CMAKE_BINARY_DIR}/org/kinolune/programs/kinolune_programs_module.qmltypes
    DESTINATION ${KDE_INSTALL_QMLDIR}/org/kinolune/programs)

add_executable(badges_test badges_test.cpp badges.cpp badges.h statefile.cpp statefile.h)
target_link_libraries(badges_test PRIVATE Qt6::DBus Qt6::Qml)
add_test(NAME badges COMMAND badges_test)
