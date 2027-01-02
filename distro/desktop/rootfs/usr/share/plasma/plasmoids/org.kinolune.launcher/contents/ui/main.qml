// SPDX-License-Identifier: MPL-2.0
//
// The menu of the panel (DSN-078), section 11 of docs/design/os-v3/panel/README.md: search,
// "Continue watching", programs, the person and the way out. Here is the button; the popup is
// Menu.qml. Private modules of Plasma live in Backend*.qml alone. If the one with the programs
// does not load, the stock menu would not either, so the button stays and the popup says it.
import QtQuick
import QtQuick.Window

import org.kde.plasma.plasmoid

import org.kinolune.panel

PlasmoidItem {
    id: root

    readonly property Block block: Block { sizes: [Look.cell] }
    Plasmoid.constraintHints: Plasmoid.CanFillArea
    Plasmoid.icon: "kinolune-launcher"
    // The Super key and its own shortcut open and close it.
    activationTogglesExpanded: true
    preferredRepresentation: compactRepresentation
    toolTipMainText: Plasmoid.metaData.name
    toolTipSubText: Plasmoid.metaData.description

    compactRepresentation: Cell {
        name: Plasmoid.metaData.name
        description: Plasmoid.metaData.description
        radius: root.block.cellRadius
        well.lit: root.expanded
        // Plasma puts a plate of its own behind an open applet, in one shape for every view: on a
        // round island its corners stand out. Ours has the shape of the view.
        onParentChanged: {
            for (let item = parent; item; item = item.parent) {
                const plate = Array.from(item.children).find(c => c.imagePath === "widgets/tabbar");
                if (plate) {
                    plate.visible = false;
                    return;
                }
            }
        }
        onActivated: root.expanded = !root.expanded

        Glyph {
            anchors.verticalCenter: parent.verticalCenter
            name: "launcher"
            size: 24
        }
    }
    fullRepresentation: Menu {
        applet: root
        screenHeight: root.Screen.height
        screenWidth: root.Screen.width
    }
}
