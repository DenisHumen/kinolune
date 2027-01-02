// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

// A button with a word in a popup; "main" is the silver one.
Press {
    id: button

    property string text
    property bool main: false
    readonly property bool silver: main && enabled
    readonly property color ink: silver ? Kirigami.Theme.backgroundColor : Kirigami.Theme.textColor

    implicitWidth: Math.ceil(word.implicitWidth) + 32
    implicitHeight: 44
    opacity: enabled ? 1 : 0.5
    name: text
    well.raised: true
    // A plate has no step of colour when it is silver: it gives way a little instead.
    well.filled: silver
    well.opacity: silver && containsPress ? 0.80 : silver && containsMouse ? 0.90 : 1

    PanelText {
        id: word
        anchors.fill: parent
        anchors.leftMargin: 8
        anchors.rightMargin: 8
        horizontalAlignment: Text.AlignHCenter
        text: button.text
        color: button.ink
        fontSizeMode: Text.HorizontalFit
        minimumPixelSize: 11
    }
}
