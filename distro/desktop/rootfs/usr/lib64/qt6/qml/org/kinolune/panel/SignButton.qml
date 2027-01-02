// SPDX-License-Identifier: MPL-2.0
import QtQuick

// A sign alone that can be pressed: settings, back, the cross of a window. Drawn 36, pressed 44.
Press {
    id: button

    property string sign
    property real size: 36
    property real signSize: size >= 36 ? 20 : 16

    implicitWidth: size
    implicitHeight: size
    radius: 8
    grow: Math.max(0, Math.min(8, (44 - size) / 2))

    Glyph {
        anchors.centerIn: parent
        name: button.sign
        size: button.signSize
    }
}
