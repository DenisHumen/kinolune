// SPDX-License-Identifier: MPL-2.0
//
// The menu of the panel (DSN-078), section 11 of docs/design/os-v3/panel/README.md: search,
// "Continue watching", programs, the person and the way out. Button.qml is in the panel, Menu.qml
// is the popup, private modules of Plasma live in Backend*.qml alone.
// A computer without a menu is a broken computer, so this file uses nothing of ours. If our module
// does not load, Spare.qml shows a plain list of programs; if the module of Plasma with the
// programs does not load, the menu keeps everything else and says it.
import QtQuick
import QtQuick.Window

import org.kde.plasma.plasmoid

PlasmoidItem {
    id: root

    readonly property Component menu: Qt.createComponent("Menu.qml")
    readonly property bool whole: menu.status === Component.Ready
    readonly property Component shape: Qt.createComponent("Shape.qml")
    readonly property var block: shape.status === Component.Ready ? shape.createObject(root) : null
    // Kept here: Plasma holds the two below without owning them, and they would be swept away.
    readonly property Component button: Qt.createComponent(whole ? "Button.qml" : "SpareButton.qml")
    readonly property Component popup: whole ? menu : Qt.createComponent("Spare.qml")
    readonly property real screenHeight: Screen.height
    readonly property real screenWidth: Screen.width

    Plasmoid.constraintHints: Plasmoid.CanFillArea
    Plasmoid.icon: "kinolune-launcher"
    // The Super key and its own shortcut open and close it.
    activationTogglesExpanded: true
    preferredRepresentation: compactRepresentation
    toolTipMainText: Plasmoid.metaData.name
    toolTipSubText: Plasmoid.metaData.description

    compactRepresentation: button
    fullRepresentation: popup

    Component.onCompleted: {
        if (!whole) {
            console.warn(menu.errorString());
        }
    }
}
