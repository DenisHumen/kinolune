// SPDX-License-Identifier: MPL-2.0
//
// A film slot that only stands there, for pictures of the views until the real block is built
// (panel-shots.sh --film). It is the smallest whole block there is: see distro/desktop/README.md.
import QtQuick
import QtQuick.Layouts

import org.kde.plasma.plasmoid

import org.kinolune.panel

PlasmoidItem {
    id: root

    // Picture, text and ring; the same without room for "back" and "forward"; picture and ring.
    readonly property Block block: Block { sizes: [264, 264, 128] }

    preferredRepresentation: compactRepresentation
    Plasmoid.constraintHints: Plasmoid.CanFillArea
    toolTipMainText: "Sintel"

    compactRepresentation: Cell {
        name: "Sintel"
        description: "8 min left"
        radius: root.block.cellRadius
        well.raised: root.block.wells
        well.open: root.expanded
        padding: 6
        Layout.minimumWidth: root.block.sizes[root.block.level]
        Layout.preferredWidth: Layout.minimumWidth
        Layout.maximumWidth: Layout.minimumWidth
        onActivated: root.expanded = !root.expanded

        Item {
            width: root.block.sizes[root.block.level] - 12
            height: parent.height
            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: 64
                height: 36
                radius: root.block.pictureRadius
                color: "#5A3A4A"
            }
            Column {
                x: 74
                anchors.verticalCenter: parent.verticalCenter
                visible: root.block.level < 2
                PanelText { text: "Sintel" }
                PanelText { role: "second"; text: "8 min left" }
            }
            Ring {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                progress: 0.45
            }
        }
    }
    fullRepresentation: PopupFrame {
        heading: "Sintel"
        contentWidth: 368
        PanelText { role: "body"; text: "A stand-in" }
    }
}
