// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// On and off at the head of a page.
Press {
    id: box

    implicitWidth: 44
    implicitHeight: 26
    grow: 9
    checkable: true
    radius: 13
    well.raised: true
    well.filled: checked
    Rectangle {
        x: box.checked ? parent.width - width - 4 : 4
        anchors.verticalCenter: parent.verticalCenter
        width: 18
        height: 18
        radius: 9
        color: box.checked ? Kirigami.Theme.backgroundColor : Kirigami.Theme.textColor
        Behavior on x { NumberAnimation { duration: Kirigami.Units.shortDuration } }
    }
}
