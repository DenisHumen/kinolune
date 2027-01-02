// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.plasma.plasmoid

import org.kinolune.panel

// The menu in the panel. "root" is main.qml.
Cell {
    name: Plasmoid.metaData.name
    description: Plasmoid.metaData.description
    radius: root.block.cellRadius
    well.lit: root.expanded
    // Plasma puts a plate of its own behind an open applet, in one shape for every view: on a round
    // island its corners stand out. Ours has the shape of the view.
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
