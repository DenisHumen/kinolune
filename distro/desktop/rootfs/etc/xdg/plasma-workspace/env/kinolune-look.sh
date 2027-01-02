# SPDX-License-Identifier: MPL-2.0
# shellcheck shell=sh
# DSN-023: our lock and leave screens, as long as the global theme is ours. Who
# chooses Breeze in System Settings has the stock ones from the next login.
# Plasma hands its variables to the services of the user, where they outlive the
# session (TV mode and back): so the variable is set in both cases, and never twice.
kinolune_qml=/usr/share/kinolune-os/qml
kinolune_rest=":${QML_IMPORT_PATH:-}:"
while case "${kinolune_rest}" in *":${kinolune_qml}:"*) true ;; *) false ;; esac do
    kinolune_rest="${kinolune_rest%%":${kinolune_qml}:"*}:${kinolune_rest#*":${kinolune_qml}:"}"
done
kinolune_rest="${kinolune_rest#:}"
kinolune_rest="${kinolune_rest%:}"
case "$(kreadconfig6 --file kdeglobals --group KDE --key LookAndFeelPackage 2>/dev/null)" in
org.kinolune.*) QML_IMPORT_PATH="${kinolune_qml}${kinolune_rest:+:${kinolune_rest}}" ;;
*) QML_IMPORT_PATH="${kinolune_rest}" ;;
esac
export QML_IMPORT_PATH
unset kinolune_qml kinolune_rest
