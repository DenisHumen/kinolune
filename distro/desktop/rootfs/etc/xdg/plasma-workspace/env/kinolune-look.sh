# SPDX-License-Identifier: MPL-2.0
# shellcheck shell=sh
# DSN-023: our lock and leave screens, as long as the global theme is ours. Who
# chooses Breeze in System Settings has the stock ones from the next login.
case "$(kreadconfig6 --file kdeglobals --group KDE --key LookAndFeelPackage 2>/dev/null)" in
org.kinolune.*) export QML_IMPORT_PATH="/usr/share/kinolune-os/qml${QML_IMPORT_PATH:+:${QML_IMPORT_PATH}}" ;;
esac
