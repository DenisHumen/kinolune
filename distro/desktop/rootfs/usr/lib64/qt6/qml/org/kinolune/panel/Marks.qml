// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

// Marks under the icon of a program: one mark is one window, up to three; the one in use is long.
// While something is copied or downloaded a line stands in their place.
Item {
    id: marks

    property int count: 0
    property int active: -1 // which of them is in use
    property real progress: -1 // 0 to 1, or nothing

    implicitWidth: 34
    implicitHeight: 4

    Row {
        anchors.centerIn: parent
        spacing: 3
        visible: marks.progress < 0

        Repeater {
            model: Math.min(marks.count, 3)
            Rectangle {
                required property int index
                // The fourth window and the next ones are the third mark.
                readonly property bool on: marks.active >= 0 && Math.min(marks.active, 2) === index
                width: on ? 18 : 8
                height: 4
                radius: 2
                color: on ? Kirigami.Theme.textColor : Qt.alpha(Kirigami.Theme.textColor, Look.otherMarks)
            }
        }
    }
    Rectangle {
        anchors.fill: parent
        visible: marks.progress >= 0
        radius: 2
        color: Qt.alpha(Kirigami.Theme.textColor, 0.24)
        Rectangle {
            width: Math.max(height, parent.width * Math.max(0, Math.min(1, marks.progress)))
            height: parent.height
            radius: 2
            color: Kirigami.Theme.textColor
        }
    }
}
