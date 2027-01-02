// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts
import QtQuick.Templates as T

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// One of several pictures to choose from: a picture, its name under it, a ring round the chosen one.
T.RadioButton {
    id: choice

    default property alias picture: frame.data
    property string note
    property real pictureHeight: 96

    Layout.fillWidth: true
    Layout.minimumWidth: 0
    Layout.preferredWidth: 1 // all the same
    implicitHeight: pictureHeight + 8 + label.implicitHeight + (note ? comment.implicitHeight : 0) + 4
    hoverEnabled: true
    autoExclusive: false // the choice of the computer says which one it is, not the last press
    Accessible.name: text
    Accessible.description: note

    Keys.onLeftPressed: go(-1)
    Keys.onUpPressed: go(-1)
    Keys.onRightPressed: go(1)
    Keys.onDownPressed: go(1)
    function go(by) {
        const all = Array.from(parent.children).filter(item => item instanceof T.RadioButton && item.visible);
        all[all.indexOf(choice) + by]?.forceActiveFocus(Qt.TabFocusReason);
    }

    Item {
        id: frame
        width: parent.width
        height: choice.pictureHeight
    }
    Rectangle {
        // The chosen one has a ring with a gap; the pointer and the keyboard have thinner signs.
        anchors.fill: frame
        anchors.margins: choice.checked || choice.visualFocus ? -4 : 0
        radius: 12 - anchors.margins
        color: "transparent"
        border.width: choice.checked || choice.visualFocus ? 2 : 1
        border.color: choice.checked ? Kirigami.Theme.textColor : Qt.alpha(Kirigami.Theme.textColor, choice.visualFocus ? 0.7 : choice.hovered ? 0.5 : 0.16)
    }
    PanelText {
        id: label
        anchors.top: frame.bottom
        anchors.topMargin: 10
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        text: choice.text
        font.weight: choice.checked ? Font.DemiBold : Font.Medium
    }
    PanelText {
        id: comment
        anchors.top: label.bottom
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        visible: choice.note !== ""
        role: "second"
        text: choice.note
    }
}
