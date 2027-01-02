// SPDX-License-Identifier: MPL-2.0
//
// The way back to the television, at the end of the panel (DSN-023, DSN-078).
// Its word and its tooltip are those of the applet, metadata.json.
import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support
import org.kde.plasma.plasmoid

import org.kinolune.panel

PlasmoidItem {
    id: root

    preferredRepresentation: fullRepresentation
    // The whole height of the panel takes the press; Cell draws its plate of 48 in the middle.
    Plasmoid.constraintHints: Plasmoid.CanFillArea
    readonly property Block block: Block {
        // With the word, and the sign alone.
        sizes: [22 + 10 + Math.ceil(word.implicitWidth) + 30, Look.cell]
    }
    toolTipMainText: Plasmoid.metaData.name
    toolTipSubText: Plasmoid.metaData.description

    function open() {
        // The session asks nothing here: kinolune-session-select closes it in order.
        command.connectSource("/usr/bin/kinolune-session-select tv");
    }

    // The width of the word is known also when it is not shown: the panel asks before it chooses.
    PanelText {
        id: word
        visible: false
        text: Plasmoid.metaData.name
    }

    P5Support.DataSource {
        id: command
        engine: "executable"
        onNewData: source => disconnectSource(source)
    }

    Plasmoid.onActivated: open()

    fullRepresentation: Cell {
        id: button

        // Under the pointer the whole button is silver: it changes the whole screen.
        readonly property color ink: well.filled ? Kirigami.Theme.backgroundColor : Kirigami.Theme.textColor

        Layout.minimumWidth: vertical ? 0 : root.block.sizes[root.block.level]
        Layout.preferredWidth: vertical ? -1 : Layout.minimumWidth
        Layout.maximumWidth: vertical ? Infinity : Layout.minimumWidth
        radius: root.block.cellRadius
        name: Plasmoid.metaData.name
        description: Plasmoid.metaData.description
        well.raised: root.block.wells
        well.filled: containsMouse && !pressed

        onActivated: root.open()

        Row {
            id: line
            height: parent.height
            spacing: 10

            Glyph {
                anchors.verticalCenter: parent.verticalCenter
                name: "television"
                size: 22
                color: button.ink
            }
            PanelText {
                anchors.verticalCenter: parent.verticalCenter
                visible: !button.vertical && root.block.level === 0
                text: Plasmoid.metaData.name
                color: button.ink
            }
        }
    }
}
