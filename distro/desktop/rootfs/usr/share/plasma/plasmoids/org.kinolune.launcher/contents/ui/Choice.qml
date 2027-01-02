// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// One of a few pages in a capsule.
Touchable {
    id: choice

    property string text
    property bool chosen: false

    name: text
    height: 28
    radius: 6
    width: Math.ceil(word.implicitWidth) + 24
    reach: 2
    Accessible.role: Accessible.RadioButton
    Accessible.checkable: true
    Accessible.checked: chosen

    Rectangle {
        anchors.fill: parent
        radius: 6
        visible: choice.chosen
        color: Qt.alpha(Kirigami.Theme.textColor, Look.open)
    }
    PanelText {
        id: word
        anchors.centerIn: parent
        role: "body"
        font.weight: Font.Medium
        color: choice.chosen || choice.containsMouse ? Kirigami.Theme.textColor : Look.second(Kirigami.Theme.textColor)
        text: choice.text
    }
}
