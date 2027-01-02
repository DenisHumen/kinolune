// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

// A number in a silver circle: messages of a program, unread notices. "!" asks for an answer.
Rectangle {
    id: badge

    property int count: 0
    property bool call: false
    property real size: 18

    visible: call || count > 0
    implicitWidth: Math.max(size, number.implicitWidth + 10)
    implicitHeight: size
    radius: size / 2
    color: Kirigami.Theme.textColor

    PanelText {
        id: number
        anchors.centerIn: parent
        role: "badge"
        text: badge.call ? "!" : badge.count > 99 ? "99+" : badge.count
        color: Kirigami.Theme.backgroundColor
    }
}
