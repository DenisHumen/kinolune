// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// A button without a plate at rest: a sign, a word or both. Drawn 32, pressed 40.
Touchable {
    id: plain

    property string text
    property string sign
    property bool quiet: false // a link: the second colour until the pointer comes
    property real textLeft: sign === "" ? 10 : 36
    property real maximumWidth: 400
    readonly property color ink: quiet && !containsMouse && !activeFocus ? Look.second(Kirigami.Theme.textColor) : Kirigami.Theme.textColor

    name: text
    height: 32
    width: Math.min(maximumWidth, text === "" ? 32 : textLeft + Math.ceil(word.implicitWidth) + 10)
    reach: height < 40 ? 4 : 0

    Glyph {
        x: plain.text === "" ? (plain.width - width) / 2 : 10
        anchors.verticalCenter: parent.verticalCenter
        name: plain.sign
        size: 18
        color: plain.ink
    }
    PanelText {
        id: word
        x: plain.textLeft
        width: Math.min(implicitWidth, plain.width - x - 4)
        anchors.verticalCenter: parent.verticalCenter
        role: "body"
        font.weight: Font.Medium
        color: plain.ink
        text: plain.text
    }
}
