// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.plasma.plasmoid

import org.kinolune.panel

// The menu in the panel. "root" is main.qml.
Cell {
    name: Plasmoid.metaData.name
    description: Plasmoid.metaData.description
    radius: root.block.cellRadius
    well.open: root.expanded
    onActivated: root.expanded = !root.expanded

    Glyph {
        anchors.verticalCenter: parent.verticalCenter
        name: "launcher"
        size: 24
    }
}
