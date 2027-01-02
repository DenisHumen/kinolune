// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// A round button of the player: a sign, or the ring with the progress.
MouseArea {
    id: button

    property string sign
    property string name
    property real size: 36
    property real signSize: 24
    property bool filled: false
    property bool ring: false
    property real progress: 0

    signal activated

    implicitWidth: size
    implicitHeight: size
    hoverEnabled: enabled
    activeFocusOnTab: enabled && visible
    opacity: enabled ? 1 : 0.4
    onClicked: activated()
    Keys.onPressed: event => {
        if ([Qt.Key_Space, Qt.Key_Enter, Qt.Key_Return, Qt.Key_Select].includes(event.key)) {
            event.accepted = true;
            if (!event.isAutoRepeat) {
                activated();
            }
        }
    }
    Accessible.role: Accessible.Button
    Accessible.name: name
    Accessible.focusable: true
    Accessible.onPressAction: activated()

    Well {
        anchors.fill: parent
        radius: width / 2
        hovered: button.containsMouse
        pressed: button.pressed
    }
    Rectangle {
        // 2 px off: on the ring of the progress itself it would not be seen.
        anchors.fill: parent
        anchors.margins: -4
        visible: button.activeFocus
        radius: width / 2
        color: "transparent"
        border.width: 2
        border.color: Kirigami.Theme.textColor
    }
    Loader {
        anchors.centerIn: parent
        sourceComponent: button.ring ? circle : glyph
    }
    Component {
        id: circle
        Ring {
            size: button.size
            signSize: button.signSize
            sign: button.sign
            progress: button.progress
        }
    }
    Component {
        id: glyph
        Glyph {
            name: button.sign
            size: button.signSize
            filled: button.filled
            stroke: button.filled ? 1.5 * size / 24 : Look.stroke(size)
        }
    }
}
