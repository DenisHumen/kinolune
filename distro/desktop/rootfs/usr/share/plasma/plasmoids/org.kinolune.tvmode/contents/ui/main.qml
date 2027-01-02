// SPDX-License-Identifier: MPL-2.0
//
// The way back to the television: a capsule at the end of the panel (DSN-023).
// Its word and its tooltip are those of the applet, metadata.json.
import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasma5support as P5Support
import org.kde.plasma.plasmoid

PlasmoidItem {
    id: root

    readonly property bool vertical: Plasmoid.formFactor === PlasmaCore.Types.Vertical

    preferredRepresentation: fullRepresentation
    toolTipMainText: Plasmoid.metaData.name
    toolTipSubText: Plasmoid.metaData.description

    function open() {
        // The session asks nothing here: kinolune-session-select closes it in order.
        command.connectSource("/usr/bin/kinolune-session-select tv");
    }

    P5Support.DataSource {
        id: command
        engine: "executable"
        onNewData: source => disconnectSource(source)
    }

    Plasmoid.onActivated: open()

    fullRepresentation: MouseArea {
        id: button

        Layout.minimumWidth: root.vertical ? 0 : capsule.width + 8
        Layout.preferredWidth: Layout.minimumWidth
        Layout.maximumWidth: root.vertical ? Infinity : Layout.minimumWidth
        Layout.minimumHeight: root.vertical ? 44 : 0
        Layout.maximumHeight: root.vertical ? 44 : Infinity
        hoverEnabled: true
        activeFocusOnTab: true

        onClicked: root.open()
        Keys.onPressed: event => {
            if ([Qt.Key_Space, Qt.Key_Enter, Qt.Key_Return, Qt.Key_Select].includes(event.key)) {
                event.accepted = true;
                root.open();
            }
        }

        Accessible.role: Accessible.Button
        Accessible.name: Plasmoid.metaData.name
        Accessible.description: Plasmoid.metaData.description
        Accessible.onPressAction: root.open()

        Rectangle {
            id: capsule

            anchors.centerIn: parent
            width: root.vertical ? Math.min(36, button.width) : line.implicitWidth + 28
            height: 36
            radius: height / 2
            color: Qt.alpha(Kirigami.Theme.textColor, button.pressed ? 0.24 : button.containsMouse ? 0.16 : 0.08)
            border.width: button.activeFocus ? 2 : 0
            border.color: Kirigami.Theme.textColor

            Behavior on color {
                ColorAnimation { duration: Kirigami.Units.shortDuration }
            }

            RowLayout {
                id: line
                anchors.centerIn: parent
                spacing: 8

                Kirigami.Icon {
                    source: "kinolune-tv-mode"
                    isMask: true
                    color: Kirigami.Theme.textColor
                    Layout.preferredWidth: 18
                    Layout.preferredHeight: 18
                }

                Text {
                    visible: !root.vertical
                    text: Plasmoid.metaData.name
                    textFormat: Text.PlainText
                    color: Kirigami.Theme.textColor
                    font.family: Kirigami.Theme.defaultFont.family
                    font.pointSize: Kirigami.Theme.defaultFont.pointSize
                    font.weight: Font.Medium
                }
            }
        }
    }
}
